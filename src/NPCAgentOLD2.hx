package;

import haxe.Json;
import haxe.io.Bytes;
import sys.net.Host;
import sys.net.Socket;
import sys.thread.Thread;

typedef ChatMessage = {
    var role:String;
    var content:String;
}

typedef NPCAction = {
    var type:String;            // z.B. "open_door", "give_item", "give_gold", "take_gold", "attack", "follow", "end_chat"
    var targets:Array<String>;  // z.B. ["player_1"], ["player_1", "player_2"] oder ["npc_guard_01"]
    var item:String;            // z.B. "health_potion", "forge_gate" oder "" falls kein Item/Objekt betroffen
    var quantity:Int;           // Menge (z.B. 2 Tränke, 20 Gold; Standard: 1)
}

typedef NPCResponse = {
    var mood:String;            // Zuerst Stimmung festlegen verbessert die Action-Logik!
    var reply:String;
    var actions:Array<NPCAction>;
}

typedef NPCSaveData = {
    var npcId:String;
    var basePersona:String;
    var worldState:String;
    var longTermSummary:String;
    var history:Array<ChatMessage>;
}

private typedef QueuedRequest = {
    var input:String;
    var maxTokens:Int;
    var onTextToken:String->Void;
    var onComplete:NPCResponse->Void;
}

class NPCAgent {
    public var npcId:String;
    public var history:Array<ChatMessage>;
    public var longTermSummary:String = "";
    public var worldState:String = "";
    public var isBusy(default, null):Bool = false;

    private var basePersona:String;
    private var maxTurnsBeforeSummary:Int;
    private var port:Int;
    private var isSummarizing:Bool = false;
    private var requestQueue:Array<QueuedRequest> = [];
    private var activeSocket:Socket = null;

    public function new(npcId:String, basePersona:String, maxTurnsBeforeSummary:Int = 8, port:Int = 8080) {
        this.npcId = npcId;
        this.basePersona = basePersona;
        this.maxTurnsBeforeSummary = maxTurnsBeforeSummary;
        this.port = port;
        this.history = [
            { role: "system", content: buildSystemPrompt() }
        ];
    }

    /**
     * Aktualisiert den Weltzustand inklusive aller anwesenden Player- & NPC-IDs.
     */
    public function setWorldState(stateDescription:String):Void {
        this.worldState = StringTools.trim(stateDescription);
        this.history[0].content = buildSystemPrompt();
    }

    /**
     * Standard-Dialog (adressiert automatisch "player_1").
     */
    public function talk(
        playerMessage:String,
        onTextToken:String->Void,
        onComplete:NPCResponse->Void
    ):Void {
        sayFrom("player_1", playerMessage, onTextToken, onComplete);
    }

    /**
     * Dialog von einem bestimmten Spieler oder anderen NPC (z.B. "player_2" oder "npc_elena").
     */
    public function sayFrom(
        speakerId:String,
        message:String,
        onTextToken:String->Void,
        onComplete:NPCResponse->Void
    ):Void {
        enqueueRequest({
            input: '[$speakerId sagt]: $message',
            maxTokens: 250,
            onTextToken: onTextToken,
            onComplete: onComplete
        }, false);
    }

    /**
     * Lässt den NPC auf ein Ereignis reagieren (kann ebenfalls Entity-IDs nennen).
     */
    public function triggerEvent(
        eventDescription:String,
        onTextToken:String->Void,
        onComplete:NPCResponse->Void,
        highPriority:Bool = false
    ):Void {
        var formattedEvent = '[EREIGNIS IN DER SPIELWELT]: $eventDescription\nReagiere spontan als deine Spielfigur darauf!';
        enqueueRequest({
            input: formattedEvent,
            maxTokens: 140,
            onTextToken: onTextToken,
            onComplete: onComplete
        }, highPriority);
    }

    public function cancelCurrent():Void {
        if (activeSocket != null) {
            try { activeSocket.close(); } catch (_:Dynamic) {}
            activeSocket = null;
        }
    }

    private function enqueueRequest(req:QueuedRequest, highPriority:Bool):Void {
        if (highPriority) {
            requestQueue = [req];
            cancelCurrent();
            if (!isBusy) processNextInQueue();
        } else {
            requestQueue.push(req);
            if (!isBusy) processNextInQueue();
        }
    }

    private function processNextInQueue():Void {
        if (requestQueue.length == 0) {
            isBusy = false;
            return;
        }

        isBusy = true;
        var req = requestQueue.shift();
        history.push({ role: "user", content: req.input });
        var messagesSnapshot = history.copy();

        Thread.create(() -> {
            // Schema mit Multi-Target-Array ("targets") + separatem "item"-Feld
            var actionItemSchema = {
                type: "object",
                properties: {
                    type: { 
                        type: "string", 
                        "enum": ["sell_item", "gift_item", "take_gold", "open_door", "attack", "follow", "end_chat"]
                    },
                    targets: {
                        type: "array",
                        items: { type: "string" },
                        uniqueItems: true
                    },
                    item: { type: "string" },
                    quantity: { type: "integer", minimum: 1, maximum: 10 } // <- TODO, adjust maximum
                },
                required: ["type", "targets", "item", "quantity"],
                additionalProperties: false
            };

            var schema = {
                type: "object",
                properties: {
                    mood: { type: "string", "enum": ["neutral", "happy", "angry", "suspicious", "sad"] },
                    reply: { type: "string" },
                    actions: { 
                        type: "array",
                        items: actionItemSchema
                    }
                },
                required: ["mood", "reply", "actions"],
                additionalProperties: false
            };

            var payload = {
                messages: messagesSnapshot,
                temperature: 0.7,
                max_tokens: req.maxTokens,
                stream: true,
                response_format: {
                    type: "json_schema",
                    json_schema: {
                        name: "npc_response",
                        strict: true,
                        schema: schema
                    }
                }
            };

            var rawJsonBuf = new StringBuf();
            var extractedReplyLen = 0;

            sendSocketRequest(payload, function(token:String) {
                rawJsonBuf.add(token);
                var currentReply = extractPartialReply(rawJsonBuf.toString());
                if (currentReply.length > extractedReplyLen) {
                    var deltaText = currentReply.substr(extractedReplyLen);
                    extractedReplyLen = currentReply.length;
                    haxe.EntryPoint.runInMainThread(() -> {
                        if (req.onTextToken != null) req.onTextToken(deltaText);
                    });
                }
            });

            var fullJsonStr = rawJsonBuf.toString();
            var parsedResponse:NPCResponse = { mood: "neutral", reply: "...", actions: [] };

            try {
                if (fullJsonStr.length > 0) {
                    parsedResponse = Json.parse(fullJsonStr);
                }
            } catch (e:Dynamic) {}

            haxe.EntryPoint.runInMainThread(() -> {
                history.push({ role: "assistant", content: parsedResponse.reply });
                checkAndCompressMemory();
                
                if (req.onComplete != null) req.onComplete(parsedResponse);
                processNextInQueue();
            });
        });
    }

    public function toSaveJson():String {
        var saveObj:NPCSaveData = {
            npcId: this.npcId,
            basePersona: this.basePersona,
            worldState: this.worldState,
            longTermSummary: this.longTermSummary,
            history: this.history
        };
        return Json.stringify(saveObj);
    }

    public static function fromSaveJson(jsonStr:String, maxTurnsBeforeSummary:Int = 8, port:Int = 8080):NPCAgent {
        var data:NPCSaveData = Json.parse(jsonStr);
        var agent = new NPCAgent(data.npcId, data.basePersona, maxTurnsBeforeSummary, port);
        agent.worldState = data.worldState != null ? data.worldState : "";
        agent.longTermSummary = data.longTermSummary != null ? data.longTermSummary : "";
        agent.history = data.history;
        agent.history[0].content = agent.buildSystemPrompt();
        return agent;
    }

    private function checkAndCompressMemory():Void {
        if (isSummarizing || history.length <= maxTurnsBeforeSummary + 1) return;

        isSummarizing = true;
        var toCompress = history.splice(1, 4);
        var currentSummary = longTermSummary;

        Thread.create(() -> {
            var dialogText = "";
            for (msg in toCompress) {
                dialogText += msg.role + ": " + msg.content + "\n";
            }

            var summaryPrompt = 'Fasse die wichtigsten Fakten (inklusive beteiligter Namen/IDs) aus diesem Gespräch extrem kurz in 2-3 Stichpunkten auf Deutsch zusammen. ' +
                (currentSummary != "" ? 'Bisheriges Wissen: $currentSummary\n' : '') +
                'Neuer Gesprächsabschnitt:\n$dialogText';

            var payload = {
                messages: [
                    { role: "system", content: "Du bist ein präziser Gedächtnis-Assistent. Antworte nur mit knappen Fakten." },
                    { role: "user", content: summaryPrompt }
                ],
                temperature: 0.2,
                max_tokens: 120,
                stream: false
            };

            var responseBuf = new StringBuf();
            sendSocketRequest(payload, function(chunk:String) {
                responseBuf.add(chunk);
            }, false);

            var newSummary = currentSummary;
            try {
                var parsed = Json.parse(responseBuf.toString());
				newSummary = StringTools.trim(parsed.choices[0].message.content);
			} catch (e:Dynamic) {}
			haxe.EntryPoint.runInMainThread(() -> {
				longTermSummary = newSummary;
				history[0].content = buildSystemPrompt();
				isSummarizing = false;
			});
		});
	}

	private function buildSystemPrompt():String {
		var rules =
			'\n\n[REGELN FÜR DEINE FIGUR ($npcId)]:\n' +
			'- Bleibe strikt in deiner Rolle und antworte knapp (1-3 Sätze) im vorgegebenen JSON-Format.\n' +
			'- Wenn eine Nachricht mit "[ sagt]:" beginnt, spricht die Person mit dieser ID zu dir.\n' +
			'- Wenn eine Nachricht mit "[EREIGNIS IN DER SPIELWELT]:" beginnt, passiert etwas um dich herum.\n' +
			'- Nutze "actions" für Spiel-Aktionen:\n' +
			'  * "targets": Array mit den exakten IDs der betroffenen Personen (z.B. ["player_1"], ["player_1", "player_2"] oder ["npc_guard"]). Bei Türen/Umgebung nutze [].\n' +
			'  * "item": ID des Gegenstands oder der Tür (z.B. "health_potion", "forge_gate"), sonst "".\n' +
			'  * "quantity": Stückzahl (sonst 1).' +
			"- Nutze 'sell_item' für Verkäufe (der Spieler bezahlt automatisch den Ladenpreis). 'quantity' ist immer die STÜCKZAHL (z.B. 1), niemals der Goldpreis!";
		var prompt = basePersona + rules;
		if (worldState != "") prompt += "\n\n[AKTUELLE SPIELSITUATION & ANWESENDE PERSONEN]:\n" + worldState;
		if (longTermSummary != "") prompt += "\n\n[ERINNERUNG AN BISHERIGES GESPRÄCH]:\n" + longTermSummary;
		return prompt;
	}

	private function extractPartialReply(partialJson:String):String {
		var key = '"reply"';
		var idx = partialJson.indexOf(key);
		if (idx == -1)
			return "";
		var colonIdx = partialJson.indexOf(":", idx + key.length);
		if (colonIdx == -1)
			return "";
		var startQuote = partialJson.indexOf('"', colonIdx + 1);
		if (startQuote == -1)
			return "";
		var result = new StringBuf();
		var i = startQuote + 1;
		while (i < partialJson.length) {
			var c = partialJson.charAt(i);
			if (c == "\\") {
				if (i + 1 < partialJson.length) {
					var next = partialJson.charAt(i + 1);
					if (next == "n")
						result.add("\n");
					else if (next == '"')
						result.add('"');
					else
						result.add(next);
					i += 2;
					continue;
				} else {
					break;
				}
			} else if (c == '"') {
				break;
			}
			result.add(c);
			i++;
		}
		return result.toString();
	}

	private function sendSocketRequest(payloadObj:Dynamic, onChunk:String->Void, trackAsActive:Bool = true):Void {
		var isStream:Bool = Reflect.field(payloadObj, "stream") == true;
		var socket = new Socket();
		if (trackAsActive)
			activeSocket = socket;
		try {
			socket.connect(new Host("127.0.0.1"), port);
			var body = Json.stringify(payloadObj);
			var bodyLength = Bytes.ofString(body).length;
			var request = 'POST /v1/chat/completions HTTP/1.1\r\n' + 'Host: 127.0.0.1:$port\r\n' + 'Content-Type: application/json\r\n'
				+ 'Content-Length: $bodyLength\r\n' + 'Connection: close\r\n\r\n' + body;
			socket.output.writeString(request);
			socket.output.flush();
			var line:String;
			while ((line = socket.input.readLine()) != "") {}
			if (isStream) {
				while (true) {
					line = socket.input.readLine();
					if (line == null)
						break;
					if (StringTools.startsWith(line, "data: ")) {
						var dataStr = line.substr(6);
						if (StringTools.trim(dataStr) == "[DONE]")
							break;
						try {
							var json = Json.parse(dataStr);
							var delta = json.choices[0].delta;
							if (delta != null && delta.content != null) {
								onChunk(delta.content);
							}
						} catch (e:Dynamic) {}
					}
				}
			} else {
				var fullBody = socket.input.readAll().toString();
				var jsonStart = fullBody.indexOf("{");
				var jsonEnd = fullBody.lastIndexOf("}");
				if (jsonStart != -1 && jsonEnd != -1) {
					onChunk(fullBody.substring(jsonStart, jsonEnd + 1));
				}
			}
		} catch (e:Dynamic) {}
		try {
			socket.close();
		} catch (_:Dynamic) {}
		if (trackAsActive && activeSocket == socket)
			activeSocket = null;
	}
}