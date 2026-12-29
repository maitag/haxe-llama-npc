package;

import haxe.CallStack;

import lime.app.Application;
import lime.ui.Window;


import NPCAgent.NPCResponse;

class Main extends Application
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
		var aiAvailable = false;

		LLMStartupLoader.boot(
			// 1. Wird alle 250ms aufgerufen fuer progress handler
			(progress, statusText) -> {
				trace(progress, statusText);
			},
			// 2. KI ist geladen und bereit!
			() -> {
				aiAvailable = true;
				trace("LLMA is ready.");
				llmaIsReady();
			},
			// 3. Fallback, falls blockiert, zu wenig RAM etc
			(errorMsg) -> {
				aiAvailable = false;
				throw("error, can't start llma-server.");
			}
		);
	}
	
	public function llmaIsReady()
	{
		// load old talk-state:
		// var loadedBorin = NPCAgent.fromSaveJson(sys.io.File.getContent("borin_save.json"));

		var borin = new NPCAgent(
			"npc_borin",
			'Du bist Borin, ein stolzer Zwergenschmied (Waffen- und Rüstungsschmied). Das Tor deiner Schmiede hat die Objekt-ID "forge_gate".'
		);
		var guard = new NPCAgent(
			"npc_guard_01",
			"Du bist Markus, ein pflichtbewusster aber etwas neugieriger Stadtwächter. Du bist mit Schmied Borin ('npc_borin') befreundet und hilfst ihm, Geheimnisse zu bewahren."
		);
				
		// Den anwesenden Personenkreis in beiden Agents bekannt machen
		var presentAgents = ["npc_borin", "npc_guard_01", "player_1"];
		var presentObjects  = ["chair_wooden_01", "anvil_main", "forge_gate"];
		
		borin.setWorldState("Ort: Deine Schmiede. Objekte: 'chair_wooden_01' (alter Holzstuhl), 'anvil_main' (Amboss), 'forge_gate' (Schmiedetor).",
			presentAgents, presentObjects);
		guard.setWorldState("Ort: Vor dem Schmiedetor. Aktion: auf Patrouille. Objekte: 'forge_gate' (Schmiedetor).",
			presentAgents, presentObjects);
		
		
		// 3. ConversationManager erstellen und beide NPCs registrieren
		var convManager = new NPCConversationManager();
		convManager.registerAgent(borin);
		convManager.registerAgent(guard);


		// 4. UI- & Game-Callbacks für die Live-Ausgabe (peote-view) anschließen
		var currentLineBuffer = "";

		convManager.onLineStart = (speakerId:String) -> {
			currentLineBuffer = "";
			var displayName = (speakerId == "npc_borin") ? "Borin" : "Wache Markus";
			trace('\n--- $displayName fängt an zu sprechen ---');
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
						trace('-> Aktion: Tür "${act.objectId}" wird geöffnet!');
					case "attack":
						trace('-> Aktion: $speakerId greift ${act.targets.join(", ")} an!');
					case "follow":
						trace('-> Aktion: $speakerId folgt ${act.targets.join(", ")}.');
					case "end_chat":
						trace('-> Aktion: $speakerId beendet das Gespräch.');
				}
			}
		};

		

		// belauschbares Gespräch zwischen Borin und Markus starten
		convManager.startDialogue(
			["npc_borin", "npc_guard_01"],
			"Tuschelt darüber, dass im alten Brunnen ein geheimer Schatz versteckt ist, aber niemand davon erfahren darf.",
			6
		);

		// wenn der Spieler dazwischenredet
		function onPlayerSubmitChat(inputText:String):Void {
			trace('\n[player_1 mischt sich ein]: $inputText');

			// Prüfen, ob der Spieler einen Namen erwähnt hat ("Markus" -> "npc_guard_01")
			var addressedNpc:String = null;
			if (inputText.toLowerCase().indexOf("markus") != -1) addressedNpc = "npc_guard_01";
			else if (inputText.toLowerCase().indexOf("borin") != -1) addressedNpc = "npc_borin";

			// Unterbricht den laufenden Dialog sofort und macht daraus eine 3er-Runde!
			convManager.playerInterrupt("player_1", inputText, addressedNpc);
		}

		// player input test
		haxe.Timer.delay(() -> {
			onPlayerSubmitChat("Ha! hab ich da etwas von einem Schatz gehört?");
		}, 5000);


		// after npc-conversation ends
		var eveningEventTriggered = false;
		convManager.onConversationEnd = (reason:String) -> {
			trace('Gesprächsrunde beendet ($reason).');

			if (!eveningEventTriggered) {
				eveningEventTriggered = true;

				// nach 2 sekunden dann Abend-Ereignis auslösen
				haxe.Timer.delay(() -> {
					trace('\n--- Abend-Ereignis wird ausgelöst ---');

					NPCAgent.setGlobalWorldState("Tageszeit: 22:00 Uhr (Nacht). Draußen tobt ein schweres Gewitter und die Stadttore sind geschlossen.");


					var dialogText = "";
					borin.triggerEvent(
						"Es ist spät am Abend, alle anderen sind gegangen und deine Beine schmerzen vom langen Stehen an der Esse. Setze dich auf einen Stuhl.",
						(token) -> dialogText += token,
						(res) -> {
							trace('Borin [Mood: ${res.mood}]: ${res.reply}');
							for (act in res.actions) {
								if (act.type == "sit" && act.objectId != "") {
									trace('-> Aktion: Borin läuft zu "${act.objectId}" und setzt sich hin!');
								} else if (act.type == "use_object" && act.objectId != "") {
									trace('-> Aktion: Borin arbeitet an "${act.objectId}"!');
								}
							}
						}
					);

					borin.talk("Ich will jetzt aufbrechen, wie ist das Wetter draußen?", (t) -> {}, (res) -> {
						// Borin sollte nun was dazu sagen!
						trace('Borin über die Weltlage: ${res.reply}');
					});

				}, 2000);
			}
		};


		/*
		// Spieler redet frei mit Borin
		var dialogText = "";
		borin.talk("Kannst du mir deine Geheimkammer aufschließen?",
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
			? '$playerId hat gerade "$itemName" für $goldPaid Gold in deinem Laden gekauft.'
			: '$playerId wollte "$itemName" kaufen, hatte aber nicht genug Gold dabei.';
	
			npcAgent.triggerEvent(msg,
			(token) -> dialogText += token,
			(res) -> {
				trace(npcAgent.npcId + dialogText + ' [Stimmung: ${res.mood}]');
			}
		);
	}

	// Plötzlicher Angriff (highPriority = true bricht abderes in queue sofort ab!)
	function onBorinHitByPlayer(npcAgent:NPCAgent):Void {
		var dialogText = "";
		npcAgent.triggerEvent(
			"Der Spieler hat dich mitten im Gespräch mit einer Axt geschlagen!",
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
