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

typedef NPCResponse = {
	var reply:String;   // Gesprochener Text für das Dialogfenster
	var mood:String;    // z.B. "neutral", "happy", "angry", "suspicious", "sad"
	var action:String;  // z.B. "none", "open_door", "give_gold", "attack", "end_chat"
	// var actions:Array<String>; // mehrere actions
}

typedef NPCSaveData = {
	var basePersona:String;
	var worldState:String;
	var longTermSummary:String;
	var history:Array<ChatMessage>;
}

class NPCAgentOLD {
	public var history:Array<ChatMessage>;
	public var longTermSummary:String = "";
	public var worldState:String = "";
	
	private var basePersona:String;
	private var maxTurnsBeforeSummary:Int;
	private var port:Int;
	private var isSummarizing:Bool = false;

	public function new(basePersona:String, maxTurnsBeforeSummary:Int = 8, port:Int = 8080) {
		this.basePersona = basePersona;
		this.maxTurnsBeforeSummary = maxTurnsBeforeSummary;
		this.port = port;
		this.history = [
			{ role: "system", content: buildSystemPrompt() }
		];
	}

	/**
	 * Aktualisiert den dynamischen Spielzustand (z.B. Inventar, Tageszeit, Quest-Fortschritt),
	 * ohne das Gedächtnis des NPCs zu löschen.
	 */
	public function setWorldState(stateDescription:String):Void {
		this.worldState = StringTools.trim(stateDescription);
		this.history[0].content = buildSystemPrompt();
	}

	/**
	 * Exportiert den gesamten Zustand des NPCs (Persönlichkeit, Weltwissen,
	 * Langzeitgedächtnis & aktuellen Chat) als JSON-String für dein Savegame.
	 */
	public function toSaveJson():String {
		var saveObj:NPCSaveData = {
			basePersona: this.basePersona,
			worldState: this.worldState,
			longTermSummary: this.longTermSummary,
			history: this.history
		};
		return Json.stringify(saveObj);
	}

	/**
	 * Stellt einen gespeicherten NPC aus einem Savegame-JSON-String wieder her.
	 */
	public static function fromSaveJson(jsonStr:String, maxTurnsBeforeSummary:Int = 8, port:Int = 8080):NPCAgent {
		var data:NPCSaveData = Json.parse(jsonStr);
		var agent = new NPCAgent(data.basePersona, maxTurnsBeforeSummary, port);
		agent.worldState = data.worldState != null ? data.worldState : "";
		agent.longTermSummary = data.longTermSummary != null ? data.longTermSummary : "";
		agent.history = data.history;
		agent.history[0].content = agent.buildSystemPrompt();
		return agent;
	}

	/**
	 * Sendet eine Spielernachricht, streamt den gesprochenen Text (reply) live
	 * und liefert am Ende das geparste NPCResponse-Objekt (inkl. mood & action).
	 */
	public function talk(
		playerMessage:String,
		onTextToken:String->Void,
		onComplete:NPCResponse->Void
	):Void {
		history.push({ role: "user", content: playerMessage });
		var messagesSnapshot = history.copy();

		Thread.create(() -> {
			var schema = {
				type: "object",
				properties: {
					reply: { type: "string" },
					mood: { type: "string", "enum": ["neutral", "happy", "angry", "suspicious", "sad"] },
					action: { type: "string", "enum": ["none", "open_door", "give_gold", "give_sword", "attack", "end_chat"] }
				},
				required: ["reply", "mood", "action"],
				additionalProperties: false
			};
			/*
			// 2. JSON-Schema für mehrere Aktionen
			var schema = {
				type: "object",
				properties: {
					reply: { type: "string" },
					mood: { 
						type: "string", 
						"enum": ["neutral", "happy", "angry", "suspicious", "sad"] 
					},
					actions: { 
						type: "array",
						items: {
							type: "string",
							"enum": ["open_door", "give_gold", "attack", "end_chat"]
						},
						uniqueItems: true // avoids double items in the array
					}
				},
				required: ["reply", "mood", "actions"],
				additionalProperties: false
			};*/

			var payload = {
				messages: messagesSnapshot,
				temperature: 0.7,
				max_tokens: 250,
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
					haxe.EntryPoint.runInMainThread(() -> onTextToken(deltaText));
				}
			});

			var fullJsonStr = rawJsonBuf.toString();
			var parsedResponse:NPCResponse = { reply: "...", mood: "neutral", action: "none" };

			try {
				parsedResponse = Json.parse(fullJsonStr);
			} catch (e:Dynamic) {
				trace("JSON-Parse-Fallback aktiv: " + e);
			}

			haxe.EntryPoint.runInMainThread(() -> {
				history.push({ role: "assistant", content: parsedResponse.reply });
				checkAndCompressMemory();
				onComplete(parsedResponse);
			});
		});
	}

	/**
	 * Fasst ältere Nachrichten asynchron im Hintergrund zusammen, wenn das Limit erreicht ist.
	 */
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

			var summaryPrompt = 'Fasse die wichtigsten Fakten aus diesem Gespräch extrem kurz in 2-3 Stichpunkten auf Deutsch zusammen. ' +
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
			});

			var newSummary = currentSummary;
			try {
				var parsed = Json.parse(responseBuf.toString());
				newSummary = StringTools.trim(parsed.choices[0].message.content);
			} catch (e:Dynamic) {
				trace("Zusammenfassung fehlgeschlagen: " + e);
			}

			haxe.EntryPoint.runInMainThread(() -> {
				longTermSummary = newSummary;
				history[0].content = buildSystemPrompt();
				isSummarizing = false;
			});
		});
	}

	private function buildSystemPrompt():String {
		var prompt = basePersona + "\nAntworte immer knapp und im vorgegebenen JSON-Format.";
		if (worldState != "") {
			prompt += "\n\n[AKTUELLE SPIELSITUATION]:\n" + worldState;
		}
		if (longTermSummary != "") {
			prompt += "\n\n[ERINNERUNG AN BISHERIGES GESPRÄCH]:\n" + longTermSummary;
		}
		return prompt;
	}

	private function extractPartialReply(partialJson:String):String {
		var key = '"reply"';
		var idx = partialJson.indexOf(key);
		if (idx == -1) return "";
		
		var colonIdx = partialJson.indexOf(":", idx + key.length);
		if (colonIdx == -1) return "";
		
		var startQuote = partialJson.indexOf('"', colonIdx + 1);
		if (startQuote == -1) return "";

		var result = new StringBuf();
		var i = startQuote + 1;
		while (i < partialJson.length) {
			var c = partialJson.charAt(i);
			if (c == "\\") {
				if (i + 1 < partialJson.length) {
					var next = partialJson.charAt(i + 1);
					if (next == "n") result.add("\n");
					else if (next == '"') result.add('"');
					else result.add(next);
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

	private function sendSocketRequest(payloadObj:Dynamic, onChunk:String->Void):Void {
		var isStream:Bool = Reflect.field(payloadObj, "stream") == true;
		var socket = new Socket();
		try {
			socket.connect(new Host("127.0.0.1"), port);
			var body = Json.stringify(payloadObj);
			var bodyLength = Bytes.ofString(body).length;

			var request =
				'POST /v1/chat/completions HTTP/1.1\r\n' +
				'Host: 127.0.0.1:$port\r\n' +
				'Content-Type: application/json\r\n' +
				'Content-Length: $bodyLength\r\n' +
				'Connection: close\r\n\r\n' +
				body;

			socket.output.writeString(request);
			socket.output.flush();

			var line:String;
			while ((line = socket.input.readLine()) != "") {}

			if (isStream)
			{
				while (true) 
				{
					line = socket.input.readLine();
					if (line == null) break;
					if (StringTools.startsWith(line, "data: ")) {
						var dataStr = line.substr(6);
						if (StringTools.trim(dataStr) == "[DONE]") break;
						try {
							var json = Json.parse(dataStr);
							var delta = json.choices[0].delta;
							if (delta != null && delta.content != null) {
								onChunk(delta.content);
							}
						} catch (e:Dynamic) {}
					}
				}
			}
			else
			{
				var fullBody = socket.input.readAll().toString();
				var jsonStart = fullBody.indexOf("{");
				var jsonEnd = fullBody.lastIndexOf("}");
				if (jsonStart != -1 && jsonEnd != -1) {
					onChunk(fullBody.substring(jsonStart, jsonEnd + 1));
				}
			}
		} catch (e:Dynamic) {
			if (!Std.isOfType(e, haxe.io.Eof)) {
				trace("Socket-Fehler: " + e);
			}
		}
		
		socket.close();
	}
}