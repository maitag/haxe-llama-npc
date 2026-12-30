package;

import haxe.CallStack;

import lime.app.Application;
import lime.ui.Window;


import NPCAgent.NPCResponse;

class MainEN extends Application
{
	override function onWindowCreate():Void
	{
		switch (window.context.type)
		{
			case WEBGL, OPENGL, OPENGLES:
				try startSample(window)
				catch (_) trace(CallStack.toString(CallStack.exceptionStack()), _);
			default: throw("Sorry, only works with OpenGL.");
		}
	}
	
	// ------------------------------------------------------------
	// --------------- SAMPLE STARTS HERE -------------------------
	// ------------------------------------------------------------	
	
	public function startSample(window:Window)
	{
		LLMStartupLoader.boot(
			// PROGRESS handler calls every 250 milliseconds 
			(progress, statusText) -> {
				trace(progress, statusText);
			},
			// LLAMA is R E A :D Y
			() -> {
				trace("LLMA is ready.");
				llmaIsReady();
			},
			// ERROR
			(errorMsg) -> {
				throw("error, can't start llma-server.");
			}
		);
	}
	
	public function llmaIsReady()
	{

		// to load old talk-state:
		// var loadedBorin = NPCAgent.fromSaveJson(sys.io.File.getContent("borin_save.json"));
		
		// load global PROMPT texts
		var prompt = new NPCPrompt.EnglishRPG();

		var borin = new NPCAgent(
			"npc_borin",
			'You are Borin, a proud dwarf blacksmith (weapons and armor smith).'+
			'The gate to your forge has the object-ID "forge_gate".',
			prompt
		);
		var guard = new NPCAgent(
			"npc_guard_01",
			'You are Markus, a dutiful but somewhat curious city guard.'+
			'You are friends with Blacksmith Borin ("npc_borin") and help him keep secrets.',
			prompt
		);
				
		// Den anwesenden Personenkreis in beiden Agents bekannt machen
		var presentAgents = ["npc_borin", "npc_guard_01", "player_1"];
		var presentObjects  = ["chair_wooden_01", "anvil_main", "forge_gate"];
		
		borin.setWorldState("Place: forge. Objects: 'chair_wooden_01' (alter Holzstuhl), 'anvil_main' (anvil), 'forge_gate' (gate).",
			presentAgents, presentObjects);
		guard.setWorldState("Place: in front of the gate. Action: guarding. Objects: 'forge_gate' (gate).",
			presentAgents, presentObjects);
		
		
		// 3. ConversationManager erstellen und beide NPCs registrieren
		var convManager = new NPCConversationManager();
		convManager.registerAgent(borin);
		convManager.registerAgent(guard);


		// 4. UI- & Game-Callbacks für die Live-Ausgabe (peote-view) anschließen
		var currentLineBuffer = "";

		convManager.onLineStart = (speakerId:String) -> {
			currentLineBuffer = "";
			var displayName = (speakerId == "npc_borin") ? "Borin" : "Guard Markus";
			trace('\n--- $displayName starts talking ---');
		};

		convManager.onToken = (speakerId:String, token:String) -> {
			currentLineBuffer += token;
			// e.g. for Live-Typewriter in peote-view
		};

		convManager.onLineComplete = (speakerId:String, res:NPCResponse) -> {
			trace('[$speakerId | Mood: ${res.mood}]: ${res.reply}');

			// Ausgelöste Verhaltens-Aktionen im Spiel ausführen
			for (act in res.actions) {
				switch (act.type) {
					case "open_door":
						trace('-> Action: Door "${act.objectId}" opens!');
					case "attack":
						trace('-> Action: $speakerId attacks ${act.targets.join(", ")} !');
					case "follow":
						trace('-> Action: $speakerId follows ${act.targets.join(", ")}.');
					case "end_chat":
						trace('-> Action: $speakerId stops talking.');
				}
			}
		};

		

		// belauschbares Gespräch zwischen Borin und Markus starten
		convManager.startDialogue(
			["npc_borin", "npc_guard_01"],
			"There are whispers that a secret treasure is hidden in the old well, but no one is allowed to know about it.",
			6
		);

		// wenn der Spieler dazwischenredet
		function onPlayerSubmitChat(inputText:String):Void {
			trace('\n[player_1 involves]: $inputText');

			// Prüfen, ob der Spieler einen Namen erwähnt hat ("Markus" -> "npc_guard_01")
			var addressedNpc:String = null;
			if (inputText.toLowerCase().indexOf("markus") != -1) addressedNpc = "npc_guard_01";
			else if (inputText.toLowerCase().indexOf("borin") != -1) addressedNpc = "npc_borin";

			// Unterbricht den laufenden Dialog sofort und macht daraus eine 3er-Runde!
			convManager.playerInterrupt("player_1", inputText, addressedNpc);
		}

		// player input test
		haxe.Timer.delay(() -> {
			onPlayerSubmitChat("Ha! Did I just hear something about a treasure?");
		}, 5000);


		// after npc-conversation ends
		var eveningEventTriggered = false;
		convManager.onConversationEnd = (reason:String) -> {
			trace('Talk ends ($reason).');

			if (!eveningEventTriggered) {
				eveningEventTriggered = true;

				// nach 2 sekunden dann Abend-Ereignis auslösen
				haxe.Timer.delay(() -> {
					trace('\n--- Evening Event triggers ---');

					NPCAgent.setGlobalWorldState("Time of day: 10:00 p.m. (night). A severe thunderstorm is raging outside, and the city gates are closed.");


					var dialogText = "";
					borin.triggerEvent(
						"It's late in the evening, everyone else has left, and your legs ache from standing at the stove for so long. Sit down on a chair.",
						(token) -> dialogText += token,
						(res) -> {
							trace('Borin [Mood: ${res.mood}]: ${res.reply}');
							for (act in res.actions) {
								if (act.type == "sit" && act.objectId != "") {
									trace('-> Aktion: Borin goes to "${act.objectId}" and sits down!');
								} else if (act.type == "use_object" && act.objectId != "") {
									trace('-> Aktion: Borin works on "${act.objectId}"!');
								}
							}
						}
					);

					borin.talk("I'm about to head out now. What's the weather like outside?", (t) -> {}, (res) -> {
						// Borin sollte nun was dazu sagen!
						trace('Borin about the c u r r e n t WORLD S I T U A T I O N: ${res.reply}');
					});

				}, 2000);
			}
		};


		/*
		// Spieler redet frei mit Borin
		var dialogText = "";
		borin.talk("Can you open the secred chamber please?",
			(token) -> dialogText += token,
			(res) -> {
				trace("Borin:" + dialogText);
				for (act in res.actions) {
					if (act.type == "open_door" && act.objectId == "forge_gate") {
						trace('world.openDoor("forge_gate")');
					} else if (act.type == "attack") {
						for (targetId in act.targets) trace('borinEntity.attack($targetId)');
					}
				}
			}
		);*/

	}

	// Spieler kauft etwas 
	function onShopPurchase(playerId:String, npcAgent:NPCAgent, itemName:String, goldPaid:Int, success:Bool):Void {
		var dialogText = "";
		var msg = success
			? '$playerId buyed "$itemName" for $goldPaid Gold in dyour shop.'
			: '$playerId tryed to buy "$itemName", but not enough of gold.';
	
			npcAgent.triggerEvent(msg,
			(token) -> dialogText += token,
			(res) -> {
				trace(npcAgent.npcId + dialogText + ' [Mood: ${res.mood}]');
			}
		);
	}

	// Plötzlicher Angriff (highPriority = true bricht abderes in queue sofort ab!)
	function onBorinHitByPlayer(npcAgent:NPCAgent):Void {
		var dialogText = "";
		npcAgent.triggerEvent(
			"The player hit you right in the middle of a conversation!",
			(token) -> dialogText += token,
			(res) -> {
				// res.actions enthält z.B. [{ type: "attack", target: "player", amount: 1 }]
				trace(npcAgent.npcId + dialogText);
				trace(npcAgent.npcId + ".startCombat()");
			},
			true // <--- Sofortige Unterbrechung!
		);
	}

	// ------------------------------------------------------------
	// ----------------- LIME EVENTS ------------------------------
	// ------------------------------------------------------------	

	override function onPreloadComplete():Void {
		// access embeded assets from here
	}

	override function update(deltaTime:Int):Void {
		// for game-logic update
	}

	// override function render(context:lime.graphics.RenderContext):Void {}
	// override function onRenderContextLost ():Void trace(" --- WARNING: LOST RENDERCONTEXT --- ");		
	// override function onRenderContextRestored (context:lime.graphics.RenderContext):Void trace(" --- onRenderContextRestored --- ");		

	// ----------------- MOUSE EVENTS ------------------------------
	// override function onMouseMove (x:Float, y:Float):Void {}	
	// override function onMouseDown (x:Float, y:Float, button:lime.ui.MouseButton):Void {}	
	// override function onMouseUp (x:Float, y:Float, button:lime.ui.MouseButton):Void {}	
	// override function onMouseWheel (deltaX:Float, deltaY:Float, deltaMode:lime.ui.MouseWheelMode):Void {}
	// override function onMouseMoveRelative (x:Float, y:Float):Void {}

	// ----------------- TOUCH EVENTS ------------------------------
	// override function onTouchStart (touch:lime.ui.Touch):Void {}
	// override function onTouchMove (touch:lime.ui.Touch):Void	{}
	// override function onTouchEnd (touch:lime.ui.Touch):Void {}
	
	// ----------------- KEYBOARD EVENTS ---------------------------
	// override function onKeyDown (keyCode:lime.ui.KeyCode, modifier:lime.ui.KeyModifier):Void {}	
	// override function onKeyUp (keyCode:lime.ui.KeyCode, modifier:lime.ui.KeyModifier):Void {}

	// -------------- other WINDOWS EVENTS ----------------------------
	// override function onWindowResize (width:Int, height:Int):Void { trace("onWindowResize", width, height); }
	// override function onWindowLeave():Void { trace("onWindowLeave"); }
	// override function onWindowActivate():Void { trace("onWindowActivate"); }
	// override function onWindowClose():Void { trace("onWindowClose"); }
	// override function onWindowDeactivate():Void { trace("onWindowDeactivate"); }
	// override function onWindowDropFile(file:String):Void { trace("onWindowDropFile"); }
	// override function onWindowEnter():Void { trace("onWindowEnter"); }
	// override function onWindowExpose():Void { trace("onWindowExpose"); }
	// override function onWindowFocusIn():Void { trace("onWindowFocusIn"); }
	// override function onWindowFocusOut():Void { trace("onWindowFocusOut"); }
	// override function onWindowFullscreen():Void { trace("onWindowFullscreen"); }
	// override function onWindowMove(x:Float, y:Float):Void { trace("onWindowMove"); }
	// override function onWindowMinimize():Void { trace("onWindowMinimize"); }
	// override function onWindowRestore():Void { trace("onWindowRestore"); }
	
}
