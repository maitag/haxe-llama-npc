package;

import haxe.Http;
import haxe.Json;
import sys.FileSystem;
import sys.io.Process;
import sys.thread.Thread;
import lime.app.Application;

enum LLMStatus {
	CHECKING_FILES;   // Prüft, ob Binary und .gguf existieren
	STARTING_PROCESS; // Startet llama-server.exe
	LOADING_MODEL;    // Wartet auf /health == "ok" (Modell wird in RAM/VRAM geladen)
	READY;            // Einsatzbereit!
	FAILED(reason:String); // Fehler (z.B. Antivirus-Blockade oder fehlende Datei)
}

class LLMStartupLoader {
	public static var serverProcess:Process;
	public static var status:LLMStatus = CHECKING_FILES;
	public static var progress:Float = 0.0; // 0.0 bis 1.0 für deinen peote-view Ladebalken
	
	public static inline var PORT = 8080;
	private static inline var MAX_TIMEOUT_SECONDS = 25.0; // Zeitlimit, bevor Antivirus/Freeze gemeldet wird

	/**
	 * Startet den Server asynchron und meldet Fortschritt sowie das Ergebnis sicher im Main-Thread.
	 */
	public static function boot(
		onProgress:(progress:Float, statusText:String)->Void,
		onReady:Void->Void,
		onError:(errorMessage:String)->Void
	):Void {
		
		// 1. Convert relative paths to full OS-native paths (fixes forward-slash & CWD issues)
		var relExe   = "../../../llm/llama-b13759-bin-win-vulkan-x64/llama-server";
		var relModel = "../../../llm/Phi-4-mini-instruct-Q4_K_M.gguf";

		var exePath = FileSystem.fullPath(relExe);
		var modelPath = FileSystem.fullPath(relModel);
		var llmDir = haxe.io.Path.directory(exePath);

		// On Windows, ensure backslashes are used for the executable path
		if (Sys.systemName() == "Windows") {
			exePath = StringTools.replace(exePath, "/", "\\") + ".exe" ;
			modelPath = StringTools.replace(modelPath, "/", "\\");
			llmDir = StringTools.replace(llmDir, "/", "\\");
		}

		trace(exePath, modelPath, llmDir);
		// trace("Inhalt von llm: " + sys.FileSystem.readDirectory("../../../llm"));

		if (!FileSystem.exists(exePath)) {
			fail('KI-Engine nicht gefunden ($exePath).', onError);
			return;
		}


		if (!largeFileExists(modelPath)) {
			fail('Sprachmodell nicht gefunden ($modelPath).', onError);
			return;
		}


		updateProgress(0.1, "Initialisiere KI-Engine...", onProgress);

		Thread.create(() -> {
			// 2. Prüfen, ob bereits eine alte Instanz vom letzten Crash auf Port 8080 läuft
			if (pingHealthEndpoint() == "ok") {
				haxe.EntryPoint.runInMainThread(() -> {
					status = READY;
					updateProgress(1.0, "KI-System bereit!", onProgress);
					onReady();
				});
				return;
			}

			// 3. Server-Prozess starten
			haxe.EntryPoint.runInMainThread(() -> {
				status = STARTING_PROCESS;
				updateProgress(0.2, "Starte lokalen KI-Dienst...", onProgress);
			});

			try {
				/*var args = [
					"/c", exePath,
					"-m", modelPath,
					"--host", "127.0.0.1",
					"--port", Std.string(PORT),
					"-c", "2048",
					"-np", "1",
					"-ngl", "all",
					"--flash-attn", "on",
					"--cache-type-k", "q8_0",
					"--cache-type-v", "q8_0",
					"--no-webui"
				];*/

				// hashlink sichere methode
				var commandLine = '"$exePath" -m "$modelPath" --host 127.0.0.1 --port 8080 --cors-origins localhost -lv 0 -c 2048 -np 1 -ngl all --flash-attn on --cache-type-k q8_0 --cache-type-v q8_0 --no-webui';
				trace("commandLine", commandLine);
				var cmd = 'start "" /B ' + commandLine;

				// 1. Binary-Ordner in PATH aufnehmen, damit llama-server.exe alle DLLs findet
				// var currentPath = Sys.getEnv("PATH");
				// Sys.putEnv("PATH", llmDir + ";" + currentPath);

				// Temporarily switch CWD to llmDir so Windows finds llama.dll & ggml.dll!
				var originalCwd = Sys.getCwd();
				Sys.setCwd(llmDir);
				try {
					// serverProcess = new Process(exePath, args);
					// serverProcess = new Process("cmd.exe", args);
					// serverProcess = new Process(commandLine, null);
					var exitCode = Sys.command(cmd);
					trace("Start-Befehl abgesetzt (ExitCode: " + exitCode + ")");
				} catch (innerErr:Dynamic) {
					Sys.setCwd(originalCwd);
					throw ("serverProcess error:" + innerErr);
				}
				Sys.setCwd(originalCwd);
				
				// Sauberes Beenden beim Schließen des Spiels registrieren
				haxe.EntryPoint.runInMainThread(() -> {
					Application.current.onExit.add((_) -> stop());
				});
			} catch (e:Dynamic) {
				haxe.EntryPoint.runInMainThread(() -> {
					fail('Start von llama-server blockiert (Antivirus / Berechtigungen): $e', onError);
				});
				return;
			}

			// 4. Healthcheck-Schleife (pollt /health bis das 2,5 GB Modell geladen ist)
			var startTime = Sys.time();
			var isLoaded = false;

			while ((Sys.time() - startTime) < MAX_TIMEOUT_SECONDS) {
				// Prüfen, ob der Prozess sofort wieder abgestürzt ist (z.B. fehlende DLL / Vulkan-Fehler)
				/*var exitCode = serverProcess.exitCode(false);
				if (exitCode != null) {
					var errOut = "";
					try { errOut = serverProcess.stderr.readAll().toString(); } catch (_:Dynamic) {}
					haxe.EntryPoint.runInMainThread(() -> {
						fail('KI-Prozess unerwartet beendet (Code $exitCode). Details: $errOut', onError);
					});
					return;
				}*/

				var health = pingHealthEndpoint();
				if (health == "ok") {
					isLoaded = true;
					break;
				}

				// Fortschritt zwischen 0.25 und 0.95 asymptotisch annähern (fühlt sich für Spieler flüssig an)
				var elapsed = Sys.time() - startTime;
				var simulatedProgress = 0.25 + 0.70 * (1.0 - Math.exp(-elapsed / 3.5));
				var statusMsg = (health == "loading") ? "Lade NPC-Gedächtnis in Speicher..." : "Warte auf KI-Server...";

				haxe.EntryPoint.runInMainThread(() -> {
					status = LOADING_MODEL;
					updateProgress(simulatedProgress, statusMsg, onProgress);
				});

				Sys.sleep(0.25); // 250ms warten, um CPU nicht zu belasten
			}

			// 5. Ergebnis auswerten
			haxe.EntryPoint.runInMainThread(() -> {
				if (isLoaded) {
					status = READY;
					updateProgress(1.0, "KI-System bereit!", onProgress);
					onReady();
				} else {
					stop();
					fail("Zeitüberschreitung beim Start der KI. Möglicherweise blockiert eine Firewall oder ein Antivirenprogramm die lokale Verbindung (Port 8080).", onError);
				}
			});
		});
	}

	public static function largeFileExists(path:String):Bool {
		try {
			var f = sys.io.File.read(path, true);
			f.close();
			return true;
		} catch (e:Dynamic) {
			return false;
		}
	}
	/**
	 * Fragt http://127.0.0 ab.
	 * Gibt "ok", "loading" oder "unreachable" zurück.
	 */
	private static function pingHealthEndpoint():String {
		var result = "unreachable";
		var http = new Http('http://127.0.0.1:$PORT/health');
		http.cnxTimeout = 0.5; // Kurzer Timeout, damit die Schleife nicht hängt

		http.onData = function(data:String) {
			try {
				var parsed = Json.parse(data);
				if (parsed.status == "ok") result = "ok";
				else result = "loading";
			} catch (e:Dynamic) {
				result = "loading";
			}
		};

		http.onStatus = function(code:Int) {
			// llama-server liefert HTTP 503 {"error":{"message":"Loading model"}} während des Ladens
			if (code == 503) result = "loading";
		};

		http.onError = function(_) {
			// Ignorieren, solange der Server seinen Port noch nicht geöffnet hat
		};

		try {
			http.request(false); // GET
		} catch (_:Dynamic) {}

		return result;
	}

	private static function updateProgress(val:Float, text:String, cb:(Float, String)->Void):Void {
		progress = val;
		if (cb != null) cb(val, text);
	}

	private static function fail(msg:String, cb:String->Void):Void {
		status = FAILED(msg);
		trace("[LLM Error] " + msg);
		if (cb != null) cb(msg);
	}

	public static function stop():Void {
		/*if (serverProcess != null) {
			try {
				serverProcess.kill();
				serverProcess.close();
			} catch (_:Dynamic) {}
			serverProcess = null;
		}*/
		Sys.command("taskkill /F /IM llama-server.exe > NUL 2>&1");
	}
}
