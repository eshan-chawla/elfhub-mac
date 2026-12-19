# Hindi glossary for elfhub

The terms the Hindi translation (`hi` in `elfhub/Localizable.xcstrings`) follows. Use these exact terms for any new or changed
string; CONTRIBUTING.md › "Add a language" has the workflow.

Register: everyday app Hindi, polite आप, imperatives in the -एँ form (खोलें, जोड़ें). Common English tech words in Devanagari.
Keep in Latin script: elfhub, Elf, Elfs, kit/kits, Mac, product/service/model names, file names, paths, code, ⌘ ⌥ ⌃ ⇧ Esc Return,
SF Symbol names, Markdown, URLs, Keychain, Finder, Shortcuts names, model ids. Digits stay 0–9.

## Grammar notes
- Elf is masculine: आपका Elf, आपके Elfs, मुख्य Elf ने…, Elf को…
- चैट is feminine: नई चैट, आपकी चैट, चैट्स (plural "chats" → चैट or चैट्स; use चैट्स for clarity in lists/counts).
- kit is masculine: यह kit, आपके kits. Kit command → kit कमांड (feminine: कमांड चलाई गई).
- Plurals (CLDR hi: one = 0 and 1, other): the "one" form ALWAYS keeps the number specifier, because it is also used for 0.
- When word order changes, make every specifier positional (%1$@, %2$lld). Types must stay the same.
- Words the app listens for in English only ("stop", "cancel", "wait", "hold on", "go", "yes, run", typed "allow", "continue")
  reach the text as an argument (“%@”), filled in by the app: keep the argument, never write the word yourself
  (`StringCatalogTests` fails a translation that quotes one).
- Quoted UI names (“Name chats automatically”) are translated to the same Hindi as that UI string, keeping the “ ” quotes.
- Keep \n, …, ·, —, ›, and punctuation structure. A sentence ends with the danda "।", as Apple's Hindi does; "?" and "!"
  stay. Never a danda inside a number, version, file name, address or code (12.50, soul.md, example.com).
- Headings that are Fraunces in English are set in the system font in Hindi (DesignSystem.swift): nothing to do here.
- Length: Settings row details at most 14 words, page subtitles and captions at most 80 characters (`SettingsTextLengthTests`).

## Settings pages and sections (use exactly these in “Settings › …” paths)
Settings → सेटिंग्स · General → सामान्य · Models → मॉडल · Providers and keys → प्रोवाइडर और API कीज़ ·
Tools and capabilities → टूल और क्षमताएँ · Usage and limits → उपयोग और सीमाएँ · Kits → Kits · Controls → कंट्रोल ·
Privacy and permissions → गोपनीयता और अनुमतियाँ · Dictation → डिक्टेशन · Support → सहायता · Tour → टूर ·
Official kits → आधिकारिक kits · Your kits → आपके kits · Connectors → कनेक्टर · Learning → सीखना ·
Add a model → मॉडल जोड़ें · Words to recognize → पहचानने वाले शब्द · Scheduled → शेड्यूल किए गए · Action log → ऐक्शन लॉग ·
Run traces → रन ट्रेस · Updates → अपडेट · Your Mac's data → आपके Mac का डेटा · Permissions → अनुमतियाँ · Screenshots → स्क्रीनशॉट

## macOS places (Apple's Hindi names)
System Settings → सिस्टम सेटिंग्स · Privacy & Security → गोपनीयता और सुरक्षा · Accessibility → ऐक्सेसिबिलिटी ·
Screen Recording → स्क्रीन रिकॉर्डिंग · Microphone → माइक्रोफ़ोन · Speech Recognition → स्पीच रिकग्निशन ·
Notifications → सूचनाएँ · Calendar → कैलेंडर · Reminders → रिमाइंडर · Contacts → संपर्क · Library folder → Library फ़ोल्डर ·
Input Monitoring → इनपुट मॉनिटरिंग · Login Items → लॉगिन आइटम · Automation → ऑटोमेशन · Menu bar → मेनू बार

## Core terms
main Elf → मुख्य Elf · side Elf → साइड Elf · Elf page → Elf पेज · soul → soul (soul.md) · memory → मेमोरी · skill → स्किल
chat → चैट · New chat → नई चैट · message → मैसेज · reply → जवाब · turn → बारी (or rephrase) · prompt → प्रॉम्प्ट
model → मॉडल · language model → लैंग्वेज मॉडल · speech-to-text → स्पीच-टू-टेक्स्ट · voice (TTS layer / a voice) → आवाज़
fallback model → बैकअप मॉडल · provider → प्रोवाइडर · API key → API की (plural API कीज़) · key (when clearly API) → की
sign in → साइन इन करें · sign-in → साइन-इन · account → अकाउंट · ChatGPT plan → ChatGPT प्लान · balance → बैलेंस
on this Mac → इस Mac पर · on-device → इस Mac पर / ऑन-डिवाइस · cloud → क्लाउड · local → लोकल · server → सर्वर
push-to-talk → पुश-टू-टॉक · Dictate key → डिक्टेट की · dictation → डिक्टेशन · take (one dictation) → एक बार की रिकॉर्डिंग / टेक
cleanup / clean up → साफ़ करना / सफ़ाई · snippet → स्निपेट · transcript → ट्रांसक्रिप्ट · live captions → लाइव कैप्शन
action mode → ऐक्शन मोड · screen agent → स्क्रीन एजेंट · act on your screen → आपकी स्क्रीन पर काम करना · step → स्टेप
consent / approval → मंज़ूरी · approve → मंज़ूर करें · allow → अनुमति दें · Always allow → हमेशा अनुमति दें
pointer → पॉइंटर · annotate / draw → निशान लगाना / बनाना · status pill → स्टेटस पिल · overlay → ओवरले · notepad → नोटपैड
screenshot → स्क्रीनशॉट · look at the screen → स्क्रीन देखना · private website → निजी वेबसाइट · blocklist → ब्लॉकलिस्ट
background task → बैकग्राउंड टास्क · task → टास्क (masc.) · schedule → शेड्यूल · watch (a schedule that watches a page/file) → निगरानी (fem.)
reminder → रिमाइंडर · run (noun) → रन · runs (verb) → चलता है · command → कमांड (fem.) · check (kit audit) → जाँच
browser extension → ब्राउज़र एक्सटेंशन · tab → टैब · page → पेज · web search → वेब सर्च · website → वेबसाइट · link → लिंक
folder → फ़ोल्डर · file → फ़ाइल · download → डाउनलोड · update → अपडेट · registry → रजिस्ट्री · import/export → इम्पोर्ट/एक्सपोर्ट
usage → उपयोग · tokens → टोकन · cost → खर्च · estimated → अनुमानित · spend limit → खर्च सीमा · monthly → मासिक / हर महीने
error → त्रुटि (in titles) / गड़बड़ी (conversational) · error report → त्रुटि रिपोर्ट · issue (GitHub) → issue
connector → कनेक्टर · permission → अनुमति · privacy → गोपनीयता · personal numbers → निजी नंबर

## Buttons
OK → ठीक है · Cancel → रद्द करें · Done → हो गया · Continue → जारी रखें · Save → सेव करें · Delete → डिलीट करें ·
Remove → हटाएँ · Undo → पूर्ववत करें · Try again → फिर से कोशिश करें · Retry → फिर से कोशिश करें · Stop → रोकें ·
Copy → कॉपी करें · Edit → बदलें · Open → खोलें · Close → बंद करें · Add → जोड़ें · Back → वापस · Next → आगे ·
Skip → छोड़ें · Turn on → चालू करें · Turn off → बंद करें · On → चालू · Off → बंद · Show → दिखाएँ · Hide → छिपाएँ ·
Choose… → चुनें… · Check → जाँचें · Check again → फिर से जाँचें · Learn more → और जानें · Quit → बंद करें · Pause → रोकें ·
Resume → फिर शुरू करें · Run now → अभी चलाएँ · Rename → नाम बदलें · Reset → रीसेट करें · Download → डाउनलोड करें ·
Update now → अभी अपडेट करें · Browse → ब्राउज़ करें · Send → भेजें · Replay → फिर से चलाएँ · Reload → रीलोड करें
