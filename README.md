# Lactus

Poctivý monitor iPhonu. Čte **všechno, co iOS veřejnými API dává**, u každé hodnoty ukáže zdroj, co k ní iOS chce a co o ní zamlčí. Co Lactus neukazuje, je v záložce **Mimo dosah** s důvodem. Nic si nevymýšlí.

Cíl: iPhone 17 Pro, iOS 17 a novější. Stavět s Xcode 26 (kvůli rodině Metal Apple 10 a vzhledu iOS 26); s Xcode 16 se přeloží taky, jen bez Apple 10.

## Přehled a Expert

- **Přehled** (první záložka) je jako správce úloh: Procesor, Paměť, Úložiště, Síť a Baterie, každý s malým grafem v mřížce. Ťuknutí otevře velký graf za posledních 60 s, hlavní čísla, u procesoru grafy jednotlivých jader a u paměti její složení.
- **Expert** je úplný seznam všech hodnot se zdrojem, barvou přístupu a listem „i“.

Přehled nic nového nevymýšlí: bere stejná data jako Expert. Přenos dat po síti je součet čítačů rozhraní z `getifaddrs` (Wi‑Fi a mobilní data, všechny aplikace dohromady).

## Princip

1. **Jen veřejná API.** Žádný IOKit, žádné privátní frameworky. Všechno by prošlo App Storem.
2. **Nic si nevymýšlíme.** Každý řádek má drobně uvedený zdroj (`UIDevice.batteryLevel`, `host_statistics64`…).
3. **Odvozené je označené.** Rychlost vybíjení, zatížení CPU nebo obsazené úložiště počítá aplikace sama a říká z čeho (ikona ƒ).
4. **Barva říká přístup.** Každý řádek má značku podle toho, co hodnota potřebuje (tabulka níže).
5. **Souhlas až na vyžádání.** Poloha a „Pohyb a fitness“ se žádají tlačítkem v sekci, ne při startu. Od iOS 17.4 pod Pohyb a fitness patří i barometr.
6. **Nic neopouští telefon.** Žádná síť, analytika ani ukládání. Grafy žijí jen v paměti za běhu.

## Barvy a list „i“

| Barva | Význam |
|---|---|
| zelená ✓ | veřejné API bez souhlasu, čte ho každá aplikace |
| oranžová ✋ | až po souhlasu (Poloha při používání, Pohyb a fitness); zůstává oranžová i po udělení souhlasu |
| fialová 🔑 | API existuje, ale chce entitlement od Applu (SSID, vlastní název zařízení, lux přes SensorKit). Lactus žádný nemá |
| modrá ⃠ | API existuje, Lactus ho záměrně nepoužívá (hladina mikrofonu, dB SPL z HealthKitu, test rychlosti úložiště) |
| šedá 🔒 | iOS aplikacím nedává vůbec, nebo to zařízení nemá |

Ťuknutí na řádek otevře list „i“: odkud hodnota je (přečteno, nebo spočítáno v Lactusu), přesný název API, co k ní iOS chce, stav souhlasu a co přesně souhlas odemyká, a nuance (např. že `UIDevice.batteryLevel` je od iOS 17 zaokrouhlené na 5 %). Řádek „Co znamenají barvy“ nahoře vysvětluje, kdy se barva mění.

## Co ukazuje

| Sekce | Čte (veřejné API) | Odvozuje | Šedá zóna (iOS neposkytuje) |
|---|---|---|---|
| Baterie | úroveň (od iOS 17 po 5 %), stav nabíjení, režim nízké spotřeby | rychlost změny %/h ze skoků úrovně, odhad do vybití/nabití | zdraví, cykly, teplota, napětí, proud, mAh, W nabíječky, limit nabíjení |
| Systém | thermalState, jádra (vč. výkonná/úsporná), RAM, volná/wired/komprimovaná paměť, paměť vlastní aplikace, kolik ještě smí alokovat, tlak paměti (3 stupně), uptime, boot, build | zatížení CPU celého systému a po jádrech (host_processor_info), CPU vlastní aplikace, použitá paměť | teplota °C, frekvence CPU, procesy, GPU/ANE vytížení |
| Úložiště | celkem, volné (3 varianty), název svazku, APFS, šifrování | obsazeno (bez smazatelné mezipaměti) | rozpis podle aplikací, zdraví NAND; rychlost záměrně neměří |
| Displej | jas, rozlišení, max Hz, gamut, HDR headroom, zrcadlení, senzor přiblížení (přepínač) | frekvence přidělená aplikaci (CADisplayLink, přepínač) | lux (jen SensorKit), True Tone, skutečná frekvence panelu, nity |
| Pohyb a tlak | akcelerometr, gyroskop, magnetometr, attitude, gravitace, kompas ze senzorů; po souhlasu barometr, relativní a absolutní výška, kroky, patra, tempo, aktivita | velikost zrychlení a pole | teplota a výrobce senzorů, surová data, >100 Hz |
| Poloha | oprávnění, souřadnice, přesnost, výška (MSL i WGS84), rychlost, kurz, patro, původ fixu, kompas | stáří fixu | satelity, SNR, DOP, typ fixu, zdroj (GPS/Wi‑Fi/BTS) |
| Síť | stav, rozhraní, drahé/nízká data, IPv4/6/DNS, brány, lokální IP, mobilní technologie (5G/LTE…), omezení dat | — | SSID/BSSID (jen s entitlementem), síla Wi‑Fi, dBm, Cell ID, operátor (od iOS 16.4 jen „--“) |
| Zvuk | hlasitost, výstupní a vstupní porty, dostupné mikrofony, vzorkování, latence, buffer, kanály, stav oprávnění mikrofonu | — | hladina mikrofonu a dB SPL (záměrně nepoužívá), baterie sluchátek |
| Zařízení | identifikátor modelu, kód desky, systém, IDFV, architektura, cache, GPU přes Metal (název, rodina, ray tracing), jádra Neural Engine, haptika, UWB, biometrie, kamery (foto MP, fps, zoom, ISO, blesk) | marketingový název z tabulky v aplikaci, název čipu z názvu GPU | sériové číslo, IMEI, vlastní název (jen s entitlementem), baseband |

Záložka **Mimo dosah** shrnuje všechno, co Lactus neukazuje, rozdělené podle důvodu: jen s oprávněním od Applu, záměrně nepoužité, iOS neposkytuje, zařízení nemá.

## Instalace na iPhone

Každý push na GitHub spustí workflow **Build** na macOS runneru. Ten ověří, že se projekt přeloží, a přiloží artefakt `Lactus-unsigned-ipa`.

### Varianta A: s Macem (doporučeno)

1. Otevři `Lactus.xcodeproj` v Xcode 26 (stačí i Xcode 16, ale bez rodiny Metal Apple 10 a vzhledu iOS 26).
2. V targetu Lactus › Signing & Capabilities vyber svůj **Team**. Stačí bezplatné Apple ID. Když Xcode hlásí obsazené bundle ID, změň `cloud.paja.Lactus` na cokoli vlastního.
3. Na iPhonu zapni **Režim pro vývojáře** v Nastavení › Soukromí a zabezpečení a restartuj ho.
4. Připoj iPhone kabelem, vyber ho nahoře jako cíl a dej ⌘R.
5. Při prvním spuštění povol certifikát v Nastavení › Obecné › VPN a správa zařízení.

S bezplatným Apple ID aplikace vyprší po 7 dnech; stačí ji z Xcode spustit znovu. S placeným Developer Programem platí rok.

### Varianta B: bez Macu (Windows nebo Linux)

1. Na GitHubu otevři Actions › Build › poslední zelený běh a stáhni artefakt `Lactus-unsigned-ipa`. Rozbal zip, uvnitř je `Lactus-unsigned.ipa`.
2. Nainstaluj [Sideloadly](https://sideloadly.io) nebo [AltStore](https://altstore.io) na počítač.
3. Připoj iPhone, přetáhni IPA do Sideloadly a přihlas se svým Apple ID. Nástroj aplikaci podepíše a nainstaluje.
4. Na iPhonu zapni Režim pro vývojáře a povol certifikát jako ve variantě A.

Platí stejný sedmidenní limit bezplatného Apple ID.

Kdyby Xcode projekt odmítl otevřít, je přibalený `project.yml` pro [XcodeGen](https://github.com/yonaskolb/XcodeGen): `xcodegen generate`.

## Struktura

```
Lactus/
  LactusApp.swift            vstup, start/stop podle scenePhase
  Models/Metric.swift        Metric, MetricStatus (available / derived / permission / unsupported / unavailable)
  Models/Access.swift        Access (barva řádku), AccessKind, Consent (co souhlas odemyká, jeho stav)
  Models/SensorProvider.swift protokol poskytovatele + Monitor
  Providers/*.swift          jeden soubor na sekci (Battery, System, Storage, Display, Motion, Location, Network, Audio, Hardware)
  Views/*.swift              seznam sekcí, řádky metrik, list „i“, legenda barev, Mimo dosah, O aplikaci
  Support/Sysctl.swift, Fmt.swift
Support/Info.plist           texty oprávnění, CADisableMinimumFrameDurationOnPhone
```

Nový údaj se přidává tak, že poskytovatel vrátí další `Metric` s `access` a případně `info`. UI o něm nic vědět nemusí; podle stavu skončí buď v hlavní části, nebo v Mimo dosah.

## Co by šlo přidat dál

- Widget / Live Activity s úrovní baterie a thermalState.
- Export historie grafů do CSV (zatím záměrně nic neukládáme).
- Headphone motion (AirPods) přes `CMHeadphoneMotionManager`.
- Entitlement „Access Wi‑Fi Information“, který odemkne SSID a BSSID (sílu signálu ne, ta je jen pro hotspot helper).
