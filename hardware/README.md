# Maskinvare – DCX-gateway rev A (forslag)

> **Status: hypotese.** Ingenting her er bygget eller målt. Grunnlaget er `docs/research/02-ios-ble-maskinvare.md`, med kildene K32–K74. Ikke koble noe til bilen før kretsen er testet på benk med strømbegrenset forsyning.

## Absolutte regler

- **Aldri ESP32 direkte på CAN-ledningene.** Bruk alltid en CAN-transceiver for bil, med ESD-vern.
- **Ingen 120 Ω terminering** på gatewayen. Bussene i bilen er allerede terminert.
- Stubben fra OBD-kontakten skal være kort. Uttvinnet lengde maks ca. 40 mm.
- Forsyningen fra OBD pinne 16 skal gå gjennom egen sikring, polaritetsvern og TVS.
- Gatewayen må ikke monteres permanent før hvilestrøm, vekking og elektrisk sikkerhet er målt.

## Blokkskjema

```
OBD 16 (+12 V) ─ sikring 0,5–1 A ─ revers-vern (P-FET / LM74700-Q1) ─ TVS SMCJ26A ─┬─ LMR36506-Q1 → 3,3 V → ESP32-C6, VIO
                                                                                    ├─ TPS7B81-Q1 (EN) → 5 V → VCC TCAN1042 ×2
                                                                                    └─ spenningsdeler 51k/10k → ADC1_CH2
OBD 6/14 (HS-CAN 500 k) ─ CAN-ESD ─ TCAN1042HGV-Q1 #1 ─ TXD/RXD ↔ GPIO5/GPIO4 (STB ← GPIO10)
OBD 3/11 (MS-CAN 125 k) ─ CAN-ESD ─ TCAN1042HGV-Q1 #2 ─ TXD/RXD ↔ GPIO18/GPIO6 (STB ← GPIO11)
OBD 4/5 ─ GND
```

## Komponenter

| Funksjon | Valg | Begrunnelse |
|---|---|---|
| MCU | ESP32-C6-WROOM-1-N8 | 2 TWAI-kontrollere (HS og MS samtidig), BLE 5.3, ingen TWAI-errata, Secure Boot v2 |
| CAN-transceiver | TCAN1042HGV-Q1 ×2 | AEC-Q100, ±70 V bus fault, 3,3 V VIO, standby med WUP på RXD |
| 3,3 V | LMR36506-Q1 | 3–65 V inn, 4 µA Iq |
| 5 V | TPS7B81-Q1 med EN | 2,7 µA Iq, slås av i park |
| TVS | SMCJ26A (SM8S26A for uklemt load dump) | Standoff over 24 V jump start |
| Revers-vern | P-FET med gate-zener, eller LM74700-Q1 | ISO 16750-2: −14 V i 60 s |
| 32 kHz-krystall | På GPIO0/1 | Lav strøm i light sleep med BLE |

## Pinnevalg (`idf.py menuconfig` → DCX gateway)

| Signal | GPIO | Merknad |
|---|---|---|
| HS TX / RX | 5 / 4 | RX på LP GPIO for vekking (ext1) |
| MS TX / RX | 18 / 6 | RX på LP GPIO |
| HS STB / MS STB | 10 / 11 | Høy = standby |
| VBAT ADC | 2 (ADC1_CH2) | Deler 51k/10k, ratio 6,1 |
| Benk-jumper | 20 | Bare i benkbygg. Lav = benkpolicy |
| Unngå | 8, 9, 15 (strapping), 12, 13 (USB), 0, 1 (32 kHz) | |

## Benkkort: klassisk ESP32 (WROOM-32, 4 MB)

Et vanlig ESP32-utviklingskort kan brukes på benken til å teste BLE, autentisering og HS-CAN. **Det skal aldri kobles til bilen:**

- Klassisk ESP32 har en maskinvarefeil i CAN-kontrolleren. Den kan sende dominante feilbiter også i listen-only. ESP-IDF har en omvei i programvaren, men det er ikke godt nok for en bilbuss.
- Den har bare én CAN-kontroller, så MS-CAN finnes ikke.
- Fastvaren nekter derfor å bygge bilbygg for andre brikker enn ESP32-C6.

| Signal | GPIO | Merknad |
|---|---|---|
| HS TX / RX | 33 / 32 | Til TXD / RXD på en 3,3 V CAN-transceiver |
| HS STB | 25 | Høy = standby |
| VBAT ADC | 34 (ADC1_CH6) | Samme deler som over. Kan stå åpen på benk |
| Benk-jumper | 27 | Til GND = benkpolicy og offentlig labbnøkkel. Åpen = bilpolicy |
| Unngå | 6–11 (flash), 0, 2, 5, 12, 15 (strapping), 1, 3 (USB-serie) | |

## Strømbudsjett (mål)

| Tilstand | Mål |
|---|---|
| Aktiv, BLE tilkoblet | under 60 mA |
| Parkert (CAN av, BLE sjelden annonsering) | 100–300 µA, må måles |
| Dyp park (deep sleep) | ca. 50–60 µA |
| Krav totalt i park | ≤ 1 mA |

## Fase 1 uten egen krets

- **OBDLink CX** (BLE, bare HS-CAN) og **vLinker MC+** (BLE, har MS-CAN) fungerer med appens ELM327-modus.
- **WiCAN Pro** kan være aktuell for HS og MS. BLE-detaljene er ukjente.
- **CANable 2.0** med SavvyCAN på Mac er beste verktøy for passiv reverse engineering på benk.

## Benkoppsett før bil

1. Labbforsyning 12–14 V med strømgrense på 200 mA.
2. CANable på samme buss med 120 Ω på hver ende (benkbussen er ikke en bil).
3. Kjør `dcxlab`-simulatoren mot CANable gjennom en slcan-bro (broen er ikke laget ennå), eller bruk en brukt modul fra en D4 på benk.
4. Mål hvilestrøm i alle tre tilstandene med µA-meter.
