# Discovery Control X

Diagnose-, overvåkings- og forskningssystem for en Land Rover Discovery 4 (L319, 2016, 3.0 TDV6). Systemet leser data og endrer ingenting i bilen.

![Oversikt](docs/skjermbilde-oversikt.png)

## Hva som finnes

- **iPhone-app** (SwiftUI) med disse visningene:
  - oversikt
  - status og styring (dører, vinduer, lys, luftfjæring, bremser, varmer)
  - live data med grafer
  - feilkoder per modul
  - ECU-utforsker
  - funksjonsmatrise
  - AI-mekaniker
  - CAN-forskning
  - vedlikehold
  - rapporter og innstillinger
- **Tilkoblinger:**
  - innebygd simulator
  - TCP-emulator på Mac
  - kommersiell BLE-adapter (ELM327)
  - egen ESP32-gateway (DCX Link v1)
- **ESP32-C6-gateway:** fastvare med listen-only CAN, policy i fastvaren, HMAC-autentisering og loggbuffer. Kjernen er testet på vertsmaskin. Hele fastvaren bygger med ESP-IDF v6.1.1 uten advarsler, men er ikke testet på maskinvare ennå.
- **Forskningslab** (Python):
  - virtuell CAN-buss og simulerte ECU-er
  - gateway-emulator
  - analyse av CAN-logger og signalsøk med markører
  - fuzzing av egne parsere
  - kunnskapsbase og AI-mekaniker
- **Forskningsdatabase:** 39 moduler, 29 funksjoner etter mønster fra IIDTool og SDD, PID-er og feilkoder. Hver oppføring har kilde og verifiseringsnivå.

## Kom i gang

```bash
cd lab && python3 -m dcxlab demo           # diagnoseøkt mot simulert bil
cd lab && python3 -m dcxlab serve          # emulator for appen i iOS-simulatoren
open ios/DiscoveryControlX.xcodeproj       # bygg og kjør appen
```

## Sikkerhet

Les [docs/sikkerhetspolicy.md](docs/sikkerhetspolicy.md) før appen eller gatewayen kobles til bilen. Kort fortalt:

- Mot bilen er bare standard OBD-lesing og verifisert produsentlesing tillatt.
- Skriving, sikkerhetstilgang, rutiner, sletting av feilkoder og programmering er blokkert i alle tre implementasjonene: app, gateway og lab.
- Styring av komfortfunksjoner (policy v2) sender bare bilens egne bryter-meldinger, og bare når meldingen er tatt opp fra din bil og verifisert. I dag virker styring bare mot simulatoren.

## Dokumenter

- [Utviklingsrapport](docs/UTVIKLINGSRAPPORT.md): status, testresultater og neste steg
- [Arkitektur](docs/arkitektur.md)
- [Kjøretøyforskning](docs/research/01-kjoretoy-diagnostikk.md)
- [iOS, BLE og maskinvare](docs/research/02-ios-ble-maskinvare.md)
- [Signaler og styring](docs/research/03-signaler-og-styring.md)
- [DCX Link v1](spec/dcx-link-v1.md)
- [Fastvare](firmware/README.md) og [maskinvare](hardware/README.md)

Land Rover og Discovery er varemerker for Jaguar Land Rover. Prosjektet er uavhengig og bruker ingen varemerkegrafikk.
