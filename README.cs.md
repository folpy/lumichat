# Lumichat

Minimalistický nativní macOS AI chat s vlastním API klíčem. Podporuje **OpenRouter**, **DeepSeek** a **OpenCode Go**,
streamované odpovědi, historii konverzací, přílohy/obrázky, vestavěné souborové nástroje a nástroje přes **MCP** (Model Context Protocol).

- SwiftUI, macOS 14+, žádné těžké závislosti třetích stran
- API klíče pouze v Keychain (ne v souborech ani v `UserDefaults`)
- Konverzace lokálně v `~/Library/Application Support/Lumichat/conversations.json`

## Sestavení a spuštění

V tomto prostředí není Xcode, proto se sestavuje přímým `swiftc` (stačí Command Line Tools):

```sh
./build.sh
open build/Lumichat.app
```

S Xcode lze projekt otevřít přes `Package.swift` (`swift package` / Xcode → Open Package).

## Aktualizace (Sparkle, bez Apple účtu)

Aplikace se aktualizuje sama přes [Sparkle](https://sparkle-project.org) — bez Developer ID a notarizace;
pravost aktualizací hlídá EdDSA podpis. Feed (`SUFeedURL`) míří na `appcast.xml` v kořeni repozitáře
`folpy/lumichat`, veřejný klíč je v `Resources/Info.plist` (`SUPublicEDKey`), soukromý klíč leží v Keychain
pod účtem `dev.lumichat.app` a v záloze `.sparkle/ed25519-private-key` (mimo git — **zálohuj ho i jinde,
bez něj nainstalované kopie další aktualizace nepřijmou**).

Nová verze:

```sh
./publish-release.sh          # další patch verze, celý proces níže jedním příkazem
./publish-release.sh 0.3.0    # konkrétní verze
```

Skript zavolá `release.sh 0.3.0` (zvýší build číslo, sestaví, zabalí zip a vygeneruje podepsaný
appcast do `build/releases/`), vytvoří GitHub release s tagem `v0.3.0` a přiloží k němu zip, pak
`build/releases/appcast.xml` commitne do kořene repozitáře a pushne. Ruční obdoba: zip nahraj jako
asset GitHub release a appcast commitni sám. První stažení aplikace z internetu je potřeba ručně povolit (Nastavení → Soukromí a zabezpečení →
„Otevřít stejně“), samotné aktualizace už bez ptaní projdou. Adresa feedu jde v buildu přepsat:
`LUMICHAT_FEED_URL=https://… ./build.sh`.

## Testy

```sh
./run_tests.sh
```

Testy pokrývají SSE parsing, skládání streamu, sestavení API požadavků, tool-calling smyčku enginu,
Markdown bloky, konfiguraci MCP, JSON úložiště a živý MCP server (`Tests/Support/fake_mcp_server.py`, stdio).

## Použití

1. Otevři **Nastavení** (`Cmd+,`): zvol poskytovatele (OpenRouter / DeepSeek / OpenCode Go), vlož vlastní API klíč a ulož.
2. Napiš zprávu a odešli (`Enter`). Nová konverzace: `Cmd+N`, hledání v sidebaru, mazání přes pravé tlačítko.
   Běhy v jednotlivých vláknech běží nezávisle a dál i po přepnutí na jiné vlákno (stav vlákna ukazuje sidebar);
   každé vlákno má vlastní schvalování nástrojů, otázky i chyby. Zastavit lze jen běh právě otevřeného vlákna,
   archivace/smazání běžící vlákno zastaví.
3. U OpenRouteru lze seznam modelů obnovit šipkou v Nastavení; ID modelu jde kdykoli přepsat ručně.
   Oblíbené modely se ukládají hvězdičkou (⭐) v Nastavení a zobrazují v menu modelu nad chatem.
4. Reasoner modely (např. `deepseek-reasoner`) zobrazují „Přemýšlení“ v rozbalovacím bloku.

## MCP nástroje

V záložce Nastavení → **MCP nástroje** přidej server (příkaz + argumenty, např. `npx -y @modelcontextprotocol/server-filesystem /cesta`),
nebo vzdálený server přes URL a volitelný token (přenos Streamable HTTP, tlačítko **Přidat vzdálený server**).
Konfigurace se ukládá do `~/Library/Application Support/Lumichat/mcp.json` a podporuje i formát
Claude Desktop (`mcpServers`, včetně vzdálených serverů přes `url`). Volání nástrojů se schvaluje v chatu (Povolit jednou / Vždy povolit
pro daný nástroj / Zamítnout); režim schvalování v composeru (**Ptát se / Povolit soubory a web / Povolit vše**)
rozhoduje, zda se má ptát pokaždé, jen u MCP nástrojů, anebo nikdy. Když se MCP server při běhu nespustí, aplikace start při dalším běhu zopakuje a chybu ukáže varováním v chatu, ne jen v Nastavení.

> MCP servery běží lokálně s právy uživatele, proto aplikace cílí na distribuci mimo App Store
> (Developer ID + notarizace). App Store sandbox spouštění lokálních procesů neumožňuje.

## Přílohy a soubory

- **Obrázky a textové soubory** přiložíš přes tlačítko `+` v composeru, přetažením na okno chatu,
  nebo vložením do schránky přímo v poli zprávy (`Cmd+V` – funguje i se screenshotem z CleanShotu / Cmd+Shift+4).
  Tlačítko `+` umí i interaktivní snímek obrazovky (`screencapture -i -c`). Velké obrázky se před odesláním
  zmenší na max. 2048 px (JPEG). Obrázky umí jen vision modely na OpenRouteru; DeepSeek je odmítne s vysvětlením.
  Textové soubory se přilepí do obsahu zprávy.
- **Otázky modelu** (vestavěný nástroj `ask_question`): když model potřebuje upřesnění nebo rozhodnutí, položí otázku přímo v aplikaci (karta nad composerem, volitelně s nabídkou možností) a počká na odpověď; odpověď běh dostane jako výsledek nástroje a pokračuje dál. Otázku lze přeskočit.
- **Zobrazení kroků nástrojů**: v chatu jsou u nástrojů ve výchozím stavu vidět jen stručné kroky (název nástroje, argumenty, jednořádkové shrnutí výsledku); plný výstup jde rozbalit u jednotlivé zprávy, nebo trvale zapnout v Nastavení → Obecné → „Zobrazovat podrobnosti nástrojů“.
- **Kontrola běžící stránky modelem** (vestavěné nástroje `fetch_url`, `inspect_url`): model může otevřít běžící webovou aplikaci/stránku (včetně `http://localhost:…`) a skutečně ji zkontrolovat – stažený obsah/API odpovědi, nebo stránku vykreslenou v integrovaném prohlížeči se snímkem obrazovky, viditelným textem, odkazy a přetečením přes šířku okna, v libovolné velikosti okna (např. mobilní). Funguje i bez externího Chrome MCP; když se MCP prohlížeč nespustí, aplikace to ukáže varováním v chatu.
- **Zápis souborů modelem** (vestavěné nástroje `write_file`, `read_file`, `list_directory`):
  model může připravit např. zadání pro agenta jako `ZADANI.md`. Ve výchozím režimu každé volání
  uživatel schvaluje v chatu s náhledem cesty i obsahu; zapisovat lze jen do domovského adresáře a `/tmp`.
  Režimy **Povolit soubory** / **Povolit vše** v composeru ptaní vypínají (vše, resp. jen souborové nástroje).
  Alternativně lze odpověď asistenta nebo celou konverzaci uložit tlačítky „Uložit jako soubor“ / export v záhlaví (`.md`).

Aplikace běží dál i po zavření okna – ikona v Docku zůstane aktivní (tečka) a kliknutím okno znovu otevřeš; ukončit jde přes Cmd+Q nebo pravý klik na ikonu v Docku.
Když generování doběhne na pozadí, macOS pošle notifikaci.

## Architektura

```
Sources/LumichatCore/   → logika bez GUI: poskytovatelé API, SSE/streaming, ChatEngine (tool loop), MCP klient, úložiště, Keychain, Markdown parser
Sources/Lumichat/       → tenká SwiftUI vrstva: App, ChatViewModel, obrazovky (chat, nastavení, MCP)
Tests/                     → sdílené testy (lokální runner přes swiftc + XCTest bridge pro SwiftPM)
```

Datový tok: `View → ChatViewModel → ChatEngine → Provider (SSE) / MCPToolRegistry`.
Odpovědi se streamují a vykreslují dávkovaně (50 ms), konverzace se ukládají atomicky po každé zprávě a volání nástroje.
