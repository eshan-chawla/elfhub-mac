# Spanish glossary for elfhub

The terms the Spanish translation (`es` in `elfhub/Localizable.xcstrings`) follows. Use them for any new or changed string;
CONTRIBUTING.md › "Add a language" has the workflow.

Tone: informal "tú", plain, warm, short, neutral Spanish (no region-only words; avoid both "ordenador" and "computadora" — say "Mac"; use "archivo", "carpeta", "clic", "pulsa", "escribe", "ventana", "pestaña").
Imperatives with tú: "Pulsa", "Haz clic", "Escribe", "Elige", "Abre", "Prueba", "Añade".

## Keep as is
elfhub, Elf / Elfs (never translate, never "Elfos"; gender: masculine, "el Elf", "tu Elf principal", "los Elfs"),
OpenAI, ChatGPT, Claude, Gemini, Ollama, ElevenLabs, OpenRouter, DeepSeek, Hugging Face, GitHub, Chrome, Finder, Safari,
AssemblyAI, Deepgram, Scribe, Kokoro, MLX, Sparkle, Firecrawl, Brave, Tavily, Exa, SearXNG, DuckDuckGo, Shortcuts names of
file types (.elf, .kit, PDF, CSV, Markdown, RTF), API, URL, token(s) (in AI sense keep "tokens"), Model Context Protocol, npx/uvx, PATH.
Format specifiers, \n, Markdown, SF Symbol names, ⌘ ⌥ ⌃ ⇧, Esc, Return, Tab (key names stay as written), file names, paths, code.

## Literal words the app matches (keep English inside the quotes, translate around them)
The app listens for these in English only: “stop”, “cancel”, “wait”, “hold on”, “go”, “yes, run”, typed “allow”, “continue”.
They reach the text as an argument (“%@”), filled in by the app: keep the argument, never write the word yourself
(`StringCatalogTests` fails a translation that quotes one). Settings says "these English words", so translate that.
An Elf's spoken address “%@, …” is the Elf's name; the words after it are an example and may be translated.

## Terms
- Settings → Ajustes; "Settings › Models" → "Ajustes › Modelos" (› kept)
- Settings pages: General → General; Models → Modelos; Providers and keys → Proveedores y claves;
  Tools and capabilities → Herramientas y capacidades; Usage and limits → Uso y límites; Kits → Kits;
  Privacy and permissions → Privacidad y permisos; Controls → Controles; Dictation → Dictado; Connectors → Conectores;
  Support → Ayuda; Tour → Recorrido
- macOS: System Settings → Ajustes del Sistema; Privacy & Security → Privacidad y seguridad; Accessibility → Accesibilidad;
  Screen Recording → Grabación de pantalla; Microphone → Micrófono; Speech Recognition → Reconocimiento de voz;
  Automation → Automatización; Notifications → Notificaciones; menu bar → barra de menús; Dock → Dock;
  Keychain → Llavero (macOS app/keychain storage: "tu Llavero"); Login Items → Ítems de inicio; Calendar → Calendario;
  Reminders → Recordatorios; Contacts → Contactos; Secure Event Input → Entrada segura de eventos (keep short)
- Library folder (~/Library) → carpeta Biblioteca, "la Biblioteca" (Finder's Spanish name for it; never "Library" or "Librería")
- main Elf → Elf principal; side Elf → Elf secundario; background task → tarea en segundo plano
- chat → chat (m), chats; New chat → Nuevo chat
- push-to-talk → pulsar para hablar; Dictate key → tecla Dictar; Dictate → Dictar; dictation → dictado; take (a dictation
  take) → toma
- language model → modelo de lenguaje; speech-to-text → voz a texto; text-to-speech / voice → voz; on-device / on this Mac →
  en este Mac; provider → proveedor; key (API key) → clave; sign in → iniciar sesión; sign out → cerrar sesión
- fallback model → modelo de respaldo; spend limit → límite de gasto; usage → uso
- kit → kit (m); command (kit command) → comando; official kits → kits oficiales; built-in → integrado
- screen agent → agente de pantalla; action mode → modo de acción; computer use → "control de la pantalla" (or rephrase:
  "trabajar en tu pantalla"); run (a computer-use run or a command run) → ejecución
- point · annotate · act → señalar · anotar · actuar; annotation → anotación; pointer → puntero; overlay → capa
- status pill → píldora de estado (only if visible text names it; usually avoid)
- notepad → bloc de notas; ink / draw on screen → dibujar en la pantalla; live captions → subtítulos en vivo
- schedule → programación (n) / programar (v); reminder → recordatorio; watch (an Elf watching a page) → vigilancia / vigilar
- memory → memoria; remember/forget → recordar/olvidar; soul → alma (soul.md stays); skills → habilidades
- connector → conector; tool → herramienta; approval card → tarjeta de aprobación
- Allow → Permitir; Always allow → Permitir siempre; Deny/Don't allow → No permitir; Cancel → Cancelar; Done → Listo;
  OK → OK; Continue (button) → Continuar; Back → Atrás; Next → Siguiente; Skip → Omitir; Undo → Deshacer; Delete → Eliminar;
  Remove → Quitar; Add → Añadir; Edit → Editar; Save → Guardar; Open → Abrir; Download → Descargar; Retry/Try again →
  Reintentar / Vuelve a intentarlo; Stop → Detener; Pause → Pausar; Resume → Reanudar; Learn more → Más información;
  Check balance → Consultar saldo; Check now → Comprobar ahora; Update now → Actualizar ahora; Browse → Explorar; View code → Ver código;
  Start over → Empezar de nuevo; Show more → Mostrar más; Copy → Copiar; Paste → Pegar
- private website → sitio web privado; blocked app → app bloqueada; app → app (f, "la app")
- screenshot → captura de pantalla; screen → pantalla; window → ventana; tab → pestaña; browser → navegador;
  extension → extensión; page → página; file → archivo; folder → carpeta; link → enlace
- error report → informe de error; update → actualización; release → versión
- run trace → registro de ejecución; action log → registro de acciones
- Words to recognize → Palabras que reconocer; snippets → fragmentos

## Length
Settings row details are at most 14 words (a word is a whitespace-separated token with a letter, digit or specifier) and
page subtitles, captions and layer subtitles at most 80 characters (each specifier counts as 12), as in English;
`SettingsTextLengthTests` measures every language. Keep other Settings text about as short as the English.

## Numbers
Amounts use the decimal comma (12,50); the spend-limit field reads both. Currency after the amount: "0,01 $".
