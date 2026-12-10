# Arkitektur – Discovery Control X

## Systemoversikt

```
┌─────────────────────────────── iPhone ────────────────────────────────┐
│ SwiftUI-app (DiscoveryControlX)                                        │
│  Dashboard · Live · Diagnose · ECU Explorer · AI-mekaniker · CAN Lab   │
│  Konfigurasjon · Vedlikehold · Tilkobling · Rapporter · Innstillinger  │
│         │                                                              │
│  DCXKit (Swift Package)                                                │
│   ├─ DCXCore      CAN, ISO-TP, OBD-II, UDS, policy, DCX Link, simulator│
│   │               kunnskapsbase (ECU-/funksjonsmatrise), analyse, AI   │
│   └─ DCXTransport VehicleLink-protokoll                                │
│        ├─ SimulatedLink      in-process virtuell bil (ingen maskinvare)│
│        ├─ DCXGatewayLink     Core Bluetooth → ESP32 (DCX Link v1)      │
│        └─ ELM327Link         Core Bluetooth → kommersiell BLE-adapter  │
└─────────────────┬─────────────────────────────┬────────────────────────┘
                  │ BLE GATT (DCX Link v1)      │ BLE GATT (ELM327 AT)
        ┌─────────▼─────────┐          ┌────────▼─────────┐
        │ ESP32-gateway     │          │ Kommersiell BLE  │
        │ NimBLE · TWAI     │          │ OBD-adapter      │
        │ policy · logg     │          └────────┬─────────┘
        └─────────┬─────────┘                   │
                  │ CAN (transceiver, vern)     │
        ┌─────────▼─────────────────────────────▼─────────┐
        │ OBD-II-kontakt – Discovery 4 L319 MY2016         │
        └──────────────────────────────────────────────────┘

┌──────────────────────── Forskningslab (Mac, ingen bil) ─────────────────┐
│ lab/dcxlab (Python, kun standardbibliotek)                               │
│  virtuell CAN-buss · simulerte ECU-er · ISO-TP · OBD · UDS · DCX Link    │
│  gateway-emulator · loggparser · signalanalyse · fuzzing · eksperimenter │
│  kunnskapsbase/RAG · anomalideteksjon                                    │
└──────────────────────────────────────────────────────────────────────────┘
```

## Lagdeling

| Lag | Ansvar | Kan sende til bil? |
|---|---|---|
| UI (SwiftUI) | Visning, brukerbekreftelser | Nei, kun via Diagnostics Engine eller ControlPolicy |
| AI-motor | Analyse, forklaring, kildehenvisning | Nei. Kan kun foreslå katalogoperasjoner |
| Diagnostics Engine | Forespørsler fra katalog, dekoding | Ja, via policy |
| DiagnosticPolicy | Default deny, nivå L0–L4 | – |
| StatusTracker og SignalCatalog | Dekoder kringkastede statussignaler per profil (simulator eller bil) | Nei, bare lytting |
| ControlPolicy (policy v2) | Slipper bare gjennom verifiserte bryter-meldinger når forutsetningene er målt | Ja, bare via `ControlSending` (i dag bare simulatoren) |
| VehicleLink | Transport | – |
| Gateway-policy (C) | Siste forsvarslinje før CAN | – |

## Datamodell (app)

SwiftData-modeller: `DiagnosticSession`, `StoredDTC`, `TelemetryRecording` (kompakt
binærblob per signal), `MaintenanceEntry`, `ResearchNote`. Statisk kunnskap (ECU-matrise,
funksjonsmatrise, PID-katalog) leses fra JSON i `data/` som pakkes med appen.

## Sporbarhet

Hver dataparameter og hver funksjon har feltet `verification` med én av verdiene:

| Verdi | Betydning |
|---|---|
| `standard` | Definert i åpen standard (SAE J1979 / ISO 15031 / ISO 14229 / ISO 15765) |
| `documented` | Produsentkilde eller offisiell verktøydokumentasjon |
| `observed` | Eget loggopptak, med referanse til eksperiment-ID |
| `probable` | Flere troverdige sekundærkilder |
| `hypothesis` | Uverifisert. Vises alltid merket i UI |
| `unknown` | Ukjent |

Appen viser aldri en `hypothesis`-verdi uten tydelig merking.

## Teststrategi

| Nivå | Hvor | Status |
|---|---|---|
| Enhetstester protokoll/parsing | Python `unittest`, Swift `swift test`, C host-tester | Simulert |
| Kryss-språk-testvektorer | `spec/test-vectors/*.json` | Simulert |
| Integrasjon app ↔ gateway-emulator ↔ virtuell bil | Swift + Python | Simulert |
| Fuzzing | Simulatorens ISO-TP/UDS-parser, gateway-rammeparser | Simulert |
| UI-tester | XCUITest i iOS Simulator | Simulert |
| BLE over radio | iPhone ↔ Mac-emulator / ESP32 | Krever maskinvare |
| Benktest | ESP32 + transceiver + CAN-adapter, separat strømforsyning | Krever maskinvare |
| Bil, passiv | Listen-only | Etter benktest |
| Bil, lesing | L1/L2 | Etter passiv fase |
