# Lumichat – pravidla projektu

Pravidla pro agenty pracující v tomto repozitáři. Globální instrukce (/Users/michal/.config/opencode/AGENTS.md) platí dál; tohle je doplňuje pro tento projekt.

## Základ

- Swiftová macOS aplikace, staví se bez Xcode přes `swiftc` (`./build.sh`). Testy: `./run_tests.sh` – musí projít před každým commitem a releasem.
- UI texty a komentáře česky, změny minimální a cílené.
- Ve SwiftUI vrstvě nepoužívat `@State`/`@Binding` makra (ve swiftc buildu nejsou) – přechodný stav UI patří do `ChatViewModel` (`@Observable`), vzor: `mcpIsTesting`, `expandedMCPTech`.

## Release – dělat automaticky

Po každé dokončené změně kódu release udělej automaticky, bez ptaní – dokud uživatel výslovně neřekne „bez release“ (nebo nejde o úkol, kde release nedává smysl, např. jen odpověď na dotaz bez změn v kódu).

1. `./run_tests.sh` – když testy neprojdou, release nedělej; oprav chybu, nebo se zastavíš a řekneš uživateli proč.
2. Změnu commitni (zpráva anglicky, stručná věta) a pushni na `main`.
3. Spusť `./publish-release.sh` – bez argumentu vezme další patch verzi (např. 0.3.16 → 0.3.17), zavolá `release.sh`, vytvoří GitHub release `vX.Y.Z` se zipem, commitne `Resources/Info.plist` + `appcast.xml` jako „Release X.Y.Z“ a pushne. Jinou verzi (minor/major) použij jen když to uživatel řekne: `./publish-release.sh 0.4.0`.
4. Ověř živý feed: `curl -s https://raw.githubusercontent.com/folpy/lumichat/main/appcast.xml | grep "<title>X.Y.Z</title>"`. Když se nová verze ještě neukazuje, počkej a zkus znovu (CDN může pár okamžiků servírovat starou verzi) – uživatelům se aktualizace nabídne při další kontrole v aplikaci.
5. Nainstalovanou aplikaci v `/Applications` releasem nepřepisuj – novou verzi si uživatel stáhne přes Sparkle („Zkontrolovat aktualizace…“).

`appcast.xml` nikdy needituj ručně – generuje ho `release.sh` (EdDSA podpis; soukromý klíč v `.sparkle/`, mimo git). Když `publish-release.sh` narazí (špinavý strom, existující tag, nefungující přihlášení ke GitHubu), zastav se a řekni uživateli proč – nic neobcházej silou.
