package;

import haxe.Timer;
import NPCAgent.NPCResponse;

class NPCConversationManager {
	private var agents:Map<String, NPCAgent> = new Map();
	private var participants:Array<String> = [];
	private var isConversationActive:Bool = false;
	private var currentSpeakerId:String = "";
	private var currentTurn:Int = 0;
	private var maxTurns:Int = 8;
	private var turnDelayMs:Int = 1400;
	private var activeTimer:Timer = null;
	private var turnGeneration:Int = 0; // <--- Zähler gegen veraltete Callbacks

	// UI- & Game-Callbacks
	public var onLineStart:(speakerId:String)->Void;
	public var onToken:(speakerId:String, token:String)->Void;
	public var onLineComplete:(speakerId:String, response:NPCResponse)->Void;
	public var onConversationEnd:(reason:String)->Void;

	public function new() {}

	public function registerAgent(agent:NPCAgent):Void {
		agents.set(agent.npcId, agent);
	}

	/**
	 * Startet ein belauschbares Gespräch zwischen zwei (oder mehr) NPCs.
	 */
	public function startDialogue(
		npcIds:Array<String>,
		topicPrompt:String,
		maxTurns:Int = 8
	):Void {
		if (npcIds.length < 2) return;
		if (isConversationActive) stopDialogue("Neues Gespräch gestartet");

		turnGeneration++;
		var myGen = turnGeneration;

		this.participants = npcIds.copy();
		this.isConversationActive = true;
		this.currentTurn = 0;
		this.maxTurns = maxTurns;

		var initiatorId = participants[0];
		var listenerId = participants[1];
		var initiator = agents.get(initiatorId);
		if (initiator == null) return;

		currentSpeakerId = initiatorId;
		if (onLineStart != null) onLineStart(initiatorId);

		initiator.triggerEvent(
			'Du beginnst ein Gespräch mit $listenerId. Thema: $topicPrompt',
			(token) -> {
				if (!isConversationActive || myGen != turnGeneration) return;
				if (onToken != null) onToken(initiatorId, token);
			},
			(res) -> {
				if (!isConversationActive || myGen != turnGeneration) return;
				handleTurnResult(initiatorId, res, myGen);
			}
		);
	}

	/**
	 * SPIELER-EINMISCHUNG: Der Spieler redet mitten in das laufende Gespräch hinein!
	 */
	public function playerInterrupt(playerId:String, message:String, ?targetNpcId:String):Void {
		turnGeneration++;
		var myGen = turnGeneration;

		// 1. Laufenden Timer & aktuelle KI-Generierung sofort unterbrechen
		if (activeTimer != null) {
			activeTimer.stop();
			activeTimer = null;
		}
		for (id in participants) {
			var agent = agents.get(id);
			if (agent != null) 
				for (id in participants) {
					var agent = agents.get(id);
					if (agent != null) agent.clearAndCancel();
				}
			}

		if (!isConversationActive) {
			isConversationActive = true;
			currentTurn = 0;
		}

		// 2. Entscheiden, welcher NPC als Nächstes antworten soll
		var responderId = targetNpcId;
		if (responderId == null || !agents.exists(responderId)) {
			responderId = (currentSpeakerId == participants[0] && participants.length > 1)
				? participants[1]
				: participants[0];
		}

		// 3. Allen ANDEREN NPCs den Einwurf des Spielers ins Gedächtnis schreiben
		for (id in participants) {
			if (id != responderId) {
				var bystander = agents.get(id);
				if (bystander != null) {
					bystander.history.push({
						role: "user",
						content: '[$playerId mischt sich ins Gespräch ein]: $message'
					});
				}
			}
		}

		// 4. Rundenlimit anpassen
		maxTurns = Std.int(Math.max(maxTurns, currentTurn + 3));
		currentSpeakerId = responderId;

		var responder = agents.get(responderId);
		if (responder == null) return;

		if (onLineStart != null) onLineStart(responderId);

		// 5. Gewählter NPC reagiert auf den Spieler
		responder.sayFrom(
			playerId,
			'$message\n[HINWEIS: Du befindest dich in einer Gesprächsrunde mit ${participants.join(", ")} und $playerId. Beziehe dich auf den Einwurf von $playerId!]',
			(token) -> {
				if (!isConversationActive || myGen != turnGeneration) return;
				if (onToken != null) onToken(responderId, token);
			},
			(res) -> {
				if (!isConversationActive || myGen != turnGeneration) return;
				handleTurnResult(responderId, res, myGen);
			}
		);
	}

	/**
	 * Verarbeitet die Antwort eines NPCs, verteilt sie an alle Mithörer und wählt den nächsten Sprecher.
	 */
	private function handleTurnResult(speakerId:String, res:NPCResponse, myGen:Int):Void {
		if (!isConversationActive || myGen != turnGeneration) return;

		if (onLineComplete != null) onLineComplete(speakerId, res);

		for (act in res.actions) {
			if (act.type == "end_chat" || act.type == "attack") {
				stopDialogue('Beendet durch Aktion: ${act.type}');
				return;
			}
		}

		currentTurn++;
		if (currentTurn >= maxTurns) {
			stopDialogue("Gesprächsrunde beendet");
			return;
		}

		var currentIdx = participants.indexOf(speakerId);
		var nextIdx = (currentIdx + 1) % participants.length;
		var nextSpeakerId = participants[nextIdx];

		for (id in participants) {
			if (id != speakerId && id != nextSpeakerId) {
				var listener = agents.get(id);
				if (listener != null) {
					listener.history.push({
						role: "user",
						content: '[$speakerId sagt zu der Runde]: ${res.reply}'
					});
				}
			}
		}

		activeTimer = Timer.delay(() -> {
			if (!isConversationActive || myGen != turnGeneration) return;

			var nextSpeaker = agents.get(nextSpeakerId);
			if (nextSpeaker == null) {
				stopDialogue("Teilnehmer fehlt");
				return;
			}

			var incomingText = res.reply;
			if (currentTurn == maxTurns - 1) {
				incomingText += "\n[SYSTEM-HINWEIS: Runde das Gespräch jetzt knapp ab und setze die Aktion 'end_chat'.]";
			}

			currentSpeakerId = nextSpeakerId;
			if (onLineStart != null) onLineStart(nextSpeakerId);

			nextSpeaker.sayFrom(
				speakerId,
				incomingText,
				(token) -> {
					if (!isConversationActive || myGen != turnGeneration) return;
					if (onToken != null) onToken(nextSpeakerId, token);
				},
				(nextRes) -> {
					if (!isConversationActive || myGen != turnGeneration) return;
					handleTurnResult(nextSpeakerId, nextRes, myGen);
				}
			);
		}, turnDelayMs);
	}

	public function stopDialogue(reason:String = "Gestoppt"):Void {
		if (!isConversationActive) return;
		turnGeneration++; // Invalidiert alle noch laufenden Threads/Timer sofort!
		isConversationActive = false;

		if (activeTimer != null) {
			activeTimer.stop();
			activeTimer = null;
		}

		for (id in participants) {
			var agent = agents.get(id);
			if (agent != null)
				for (id in participants) {
					var agent = agents.get(id);
					if (agent != null) agent.clearAndCancel();
				}
		}

		if (onConversationEnd != null) onConversationEnd(reason);
	}
}
