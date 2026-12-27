# DCX-gateway – fastvare for ESP32-C6

Fastvaren gjør ESP32-C6 til en BLE-gateway mellom iPhone-appen og bilens CAN-busser. Den bruker protokollen DCX Link v1 (`spec/dcx-link-v1.md`).

## Status

| Del | Status |
|---|---|
| `components/dcx_core` (protokoll, policy v1 og v2, ISO-TP, styring, gateway-tilstandsmaskin, SHA-256/HMAC) | Implementert. Testet på vertsmaskin med clang, ASan og UBSan (509 sjekker). |
| `main/` (TWAI, NimBLE, strøm, nøkler) | Bygger med ESP-IDF v6.1.1 for esp32c6, uten advarsler med `-Wall -Wextra -Werror -Wshadow`. Bilbygg og benkbygg (med deep sleep) er kompilert. **ESP32-C6 er ikke testet på maskinvare ennå.** |
| Benkkort med klassisk ESP32 | Flashet 27.12.2026. Oppstart, BLE-annonsering (`DCX-BENCH-xxxx`), sammenkobling og autentisering fra iPhone virker. Uten benk-jumper blir labbnøkkelen avvist. CAN er ikke testet. |
| Maskinvare | Se `hardware/README.md`. Kretsen er ikke laget. |

## Sikkerhet i fastvaren

- Begge CAN-kontrollere starter i **listen-only**. Da sender ikke gatewayen ACK, feilrammer eller noe annet.
- HS-CAN går over i normal modus bare når en autentisert klient velger `DIAG_READ`.
- Mister gatewayen klienten, går den tilbake til listen-only.
- Hver forespørsel går gjennom `dcx_policy_evaluate()` med bilprofilen. Policyen er den samme som i Python og Swift, og testvektorene bekrefter det.
- Disse sendes aldri til bilen:
  - skriving
  - SecurityAccess
  - programmering
  - sletting av feilkoder
  - rutiner
  - kommunikasjonskontroll
  - ukjente tjenester
- Mot bil er diagnose begrenset til HS-CAN (buss 0).
- Styring (policy v2, `CONTROL_REQUEST`) bruker katalogen i `dcx_control_catalog.c`. Den genereres fra `data/*.json` med `python3 -m dcxlab vectors`. Appen sender bare en nøkkel, aldri CAN-bytes.
- Gatewayen bedømmer forutsetninger bare med egne målinger fra bussen som er yngre enn 1 sekund. Hver bekreftelse fra appen gjelder én gang.
- Styring sendes bare på HS-CAN. MS-CAN er alltid listen-only, og `can_bus_transmit()` godtar bare buss 0.
- Ingen styrefunksjon har en verifisert melding for bilen ennå. Derfor avviser gatewayen all styring mot bilen.
- Gatewayen sender ingenting hvis den ikke har sett trafikk på bussen de siste 2 sekundene. Da sover bilen trolig, og en sending kan vekke nettverket.
- Autentisering skjer med HMAC-SHA256 over nonces og en PSK på 32 byte. Hver HELLO gir ett forsøk. Etter 5 feil stenges autentisering i 30 sekunder.
- BLE krever kryptert link (LE Secure Connections med bonding) før skriving til RX-karakteristikken.
- Benkbygg (`CONFIG_DCX_BENCH_BUILD`) slipper gjennom alle tjenester, men bare når benk-jumperen er satt. Uten jumperen gjelder bilprofilen. Benkbygg annonserer seg som `DCX-BENCH-xxxx` og skal aldri monteres i bil.

## Vertstester (uten ESP-IDF)

```bash
make -C firmware/host-tests
```

`test_vectors.h` genereres fra Python-referansen:

```bash
cd lab && python3 -m dcxlab vectors
```

## Bygg for ESP32-C6

Krever ESP-IDF v6.1.x. Testet med v6.1.1, installert i `~/esp/esp-idf`.

Størrelse (bilbygg): app ca. 680 kB (22 % av app-partisjonen på 3 MB), statisk DIRAM ca. 216 kB (49 %).

```bash
cd firmware/dcx-gateway
idf.py set-target esp32c6
idf.py menuconfig   # DCX gateway: pinner, spenningsdeler, terskler
idf.py build flash monitor
```

Benkbygg (bare isolert benk, aldri i bil):

```bash
idf.py -B build-bench -D SDKCONFIG=build-bench/sdkconfig \
  -D SDKCONFIG_DEFAULTS="sdkconfig.defaults;sdkconfig.bench" build
```

## Benkbygg for klassisk ESP32

Bare for testing på benk med et vanlig ESP32-kort (WROOM-32, 4 MB). Pinner står i `hardware/README.md`. Bilbygg for denne brikken stopper med en feilmelding.

```bash
idf.py -B build-bench-esp32 -D IDF_TARGET=esp32 -D SDKCONFIG=build-bench-esp32/sdkconfig \
  -D SDKCONFIG_DEFAULTS="sdkconfig.defaults;sdkconfig.bench" build
idf.py -B build-bench-esp32 -p /dev/cu.usbserial-0001 -b 115200 flash monitor
```

Forskjeller fra ESP32-C6:

- bare HS-CAN (`DUAL_BUS` meldes ikke til appen)
- loggbuffer på 1024 rammer i stedet for 4096
- ingen temperatursensor (`temp_c` = −128, ukjent)
- logg på UART over USB-broen, 115200 baud

## Nøkkel (PSK)

```bash
python3 firmware/tools/make_psk.py
```

Skriptet skriver ut kommandoene som lager og flasher partisjonen `dcxkeys`. Legg samme nøkkel inn i appen under Mer → Innstillinger. Uten nøkkel feiler all autentisering i bilbygg. Før gatewayen monteres i bil skal flash-kryptering og NVS-kryptering være på. Uten dem kan nøkkelen leses ut fysisk.

## Logging

- Rammer fra passiv lytting havner i en ringbuffer i RAM på 4096 rammer. Bufferen synkes med `LOG_SYNC` når telefonen kobler til igjen.
- Flash-logging er bevisst ikke slått på. 2000 rammer/s til en 1 MB-partisjon ville slitt ut flash på uker.
- Lengre logging bør gå til SD-kort eller FRAM (maskinvarerevisjon B).

## Gjenstår før bruk i bil

1. Flash et ESP32-C6-kort og test oppstart, BLE-annonsering, sammenkobling og autentisering fra appen.
2. Test på benk mot CANable og simulator (slcan-bro må lages), og deretter mot en ekte modul på benk.
3. Mål hvilestrøm (mål ≤ 1 mA), vekking og spenningsterskler.
4. Slå på flash-kryptering og Secure Boot v2.
5. Først da: passiv lytting i bil, med strømforsyning via sikring. Diagnoselesing kommer senere, etter verifisering.
