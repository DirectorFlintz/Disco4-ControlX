# DCX Link Protocol v1

Kommunikasjonsprotokoll mellom iPhone-appen (BLE central) og Discovery Control X-gatewayen
(ESP32, BLE peripheral). Samme protokoll brukes over en lokal byte-kanal i simulatoren og i
testene, slik at all protokollogikk kan verifiseres uten radio og uten bil.

Referanseimplementasjoner (skal gi identisk output for testvektorene i `spec/test-vectors/`):

| Språk | Fil |
|---|---|
| Python (lab, fasit) | `lab/dcxlab/link.py` |
| Swift (iOS) | `ios/Packages/DCXKit/Sources/DCXCore/Link/` |
| C (ESP32) | `firmware/dcx-gateway/components/dcx_core/dcx_link.c` |

Status: **implementert og testet i simulator** (alle tre språk mot felles testvektorer).
Ikke verifisert over fysisk BLE-radio ennå.

## 1. GATT-oppsett

| Element | UUID | Egenskaper |
|---|---|---|
| DCX Service | `9887E060-8F48-4228-95C5-E74684DE011B` | primary |
| RX (telefon → gateway) | `8FB3CFBC-F1BB-4EA0-96D5-ECCE5B867D2C` | Write, Write Without Response |
| TX (gateway → telefon) | `8B5E6020-DA7A-4A5E-8C06-55F51B66CA91` | Notify |
| Device Information | `180A` (standard) | Firmware Revision `2A26`, Model `2A24`, Manufacturer `2A29` |

Gatewayen annonserer DCX Service-UUID i advertising-pakken. Det gjør at iOS kan skanne etter
tjenesten også når appen ligger i bakgrunnen (iOS krever eksplisitt service-UUID i bakgrunnen).

Krav til link-lag:
- LE Secure Connections med bonding (ESP32 NimBLE `sm_sc = 1`, `sm_bonding = 1`).
- RX/TX-karakteristikkene krever kryptert forbindelse (`BLE_GATT_CHR_F_WRITE_ENC`, `READ_ENC`).
- Appen forhandler MTU; protokollen fungerer fra ATT MTU 23 og opp.

## 2. Rammeformat

Alle heltall er little-endian.

```
offset  size  felt
0       1     magic          0xDC
1       1     version        0x01
2       1     type           meldingstype (se §3)
3       1     flags          bit0 FRAG, bit1 LAST, bit2 ACK_REQ, bit3 RESERVED(MAC), bit4..7 = 0
4       2     seq            sekvensnummer per avsender (u16, wrap)
6       4     timestamp_ms   avsenderens monotone klokke i ms (u32, wrap)
10      1     frag_index     0-basert
11      1     frag_count     totalt antall fragmenter (>= 1)
12      2     payload_len    lengde på payload i DENNE rammen
14      N     payload
14+N    2     crc16          CRC-16/CCITT-FALSE over byte 0 .. 14+N-1
```

- Header = 14 byte, total overhead = 16 byte.
- CRC-16/CCITT-FALSE: poly `0x1021`, init `0xFFFF`, ingen refleksjon, xorout `0x0000`.
  Sjekkverdi for ASCII `"123456789"` er `0x29B1`.
- Maks payload per ramme = `ATT_MTU - 3 - 16`. Ved MTU 185 gir det 166 byte.
- En melding som er større enn maks payload deles i fragmenter med samme `seq`, `type` og
  `timestamp_ms`. `FRAG` settes på alle fragmenter når `frag_count > 1`, `LAST` settes på siste.
  Maks 255 fragmenter. Maks total meldingsstørrelse = 16 KiB (håndheves av mottaker).
- Mottaker forkaster rammer med feil magic, ukjent versjon, feil CRC, `payload_len` som ikke
  stemmer med rammelengden, eller fragmenter som kommer i feil rekkefølge. Forkastet ramme gir
  `ERROR` med kode `BAD_FRAME` (gatewayen rate-limiter feilmeldinger til 5/s).

## 3. Meldingstyper

| Type | Navn | Retning | Krever auth | Payload |
|---|---|---|---|---|
| `0x01` | HELLO | T→G | nei | `proto_ver u8`, `client_nonce[16]` |
| `0x02` | HELLO_ACK | G→T | nei | `proto_ver u8`, `caps u32`, `gw_nonce[16]`, `mode u8`, `fw_len u8`, `fw[fw_len]` (UTF-8) |
| `0x03` | AUTH | T→G | nei | `mac[16]` (se §4) |
| `0x04` | AUTH_RESULT | G→T | nei | `status u8` (0 = OK, 1 = avvist), `session_id u32` |
| `0x10` | MODE_SET | T→G | ja | `mode u8` |
| `0x11` | MODE_STATE | G→T | – | `mode u8`, `reason u8` |
| `0x20` | CAN_FRAMES | G→T | – | `count u8`, deretter `count` poster: `ts_us u32`, `id u32` (bit31 = 29-bit ID), `bus u8`, `dlc u8`, `data[dlc]` |
| `0x21` | FILTER_SET | T→G | ja | `count u8`, deretter `count` × (`id u32`, `mask u32`) |
| `0x30` | DIAG_REQUEST | T→G | ja | `corr u16`, `bus u8`, `tx_id u32`, `rx_id u32`, `timeout_ms u16`, `req[...]` (UDS/OBD-bytes, uten ISO-TP PCI) |
| `0x31` | DIAG_RESPONSE | G→T | – | `corr u16`, `status u8`, `rx_id u32`, `resp[...]` |
| `0x40` | STATUS | G→T | – | se §6 |
| `0x50` | LOG_SYNC_REQUEST | T→G | ja | `from_record u32` |
| `0x51` | LOG_CHUNK | G→T | – | `first_record u32`, `count u8`, poster som i `CAN_FRAMES` |
| `0x52` | LOG_SYNC_DONE | G→T | – | `next_record u32` |
| `0x60` | CONTROL_REQUEST | T→G | ja | `corr u16`, `confirm u32`, `confirmations u8`, `id_len u8`, `control_id[id_len]` (se §5.1) |
| `0x61` | CONTROL_RESULT | G→T | – | `corr u16`, `status u8`, `readback i32`, `msg[...]` (UTF-8, se §5.1) |
| `0x7E` | ACK | begge | – | `acked_seq u16`, `status u8` |
| `0x7F` | ERROR | begge | – | `code u16`, `msg[...]` (UTF-8) |

### Moduser (`mode`)

| Verdi | Navn | TWAI-modus | Beskrivelse |
|---|---|---|---|
| 0 | IDLE | stoppet | Ingen busaktivitet. Standard etter oppstart. |
| 1 | PASSIVE | listen-only | Kun mottak. TX er umulig i maskinvare (TWAI listen-only + transceiver silent). |
| 2 | DIAG_READ | normal | Sender kun forespørsler som passerer sikkerhetspolicyen (§5). |

### DIAG_RESPONSE status

| Verdi | Betydning |
|---|---|
| 0 | OK – positiv respons |
| 1 | TIMEOUT – ingen respons innen `timeout_ms` |
| 2 | NEGATIVE – ECU svarte `0x7F` (NRC i `resp`) |
| 3 | POLICY_REJECTED – blokkert av sikkerhetspolicy, ingenting sendt på bus |
| 4 | BUS_ERROR – TWAI bus-off/feil |
| 5 | NOT_AUTHENTICATED |
| 6 | WRONG_MODE – gateway er ikke i DIAG_READ |

**Funksjonelle forespørsler (`tx_id = 0x7DF`):** gatewayen samler svar fra 0x7E8–0x7EF i hele
`timeout_ms` og sender én `DIAG_RESPONSE` per ECU som svarte, alle med samme `corr`. Svarer ingen,
sendes én `DIAG_RESPONSE` med status TIMEOUT og `rx_id = 0`. Klienten avslutter innsamlingen ved
`timeout_ms` (pluss transportmargin), eller 150 ms etter siste svar. Fysiske forespørsler gir alltid
nøyaktig én `DIAG_RESPONSE`.

### ERROR-koder

| Kode | Navn |
|---|---|
| `0x0001` | BAD_FRAME |
| `0x0002` | UNSUPPORTED_TYPE |
| `0x0003` | NOT_AUTHENTICATED |
| `0x0004` | AUTH_FAILED |
| `0x0005` | REASSEMBLY_OVERFLOW |
| `0x0006` | BUSY |
| `0x0007` | INVALID_PAYLOAD |

### Capabilities (`caps`, bitmaske)

| Bit | Betydning |
|---|---|
| 0 | PASSIVE_CAPTURE |
| 1 | DIAG_READ |
| 2 | LOG_STORAGE (lokal buffer/flash) |
| 3 | BATTERY_MONITOR |
| 4 | DUAL_BUS (to CAN-kanaler) |
| 5 | SIMULATOR (gatewayen er en emulator, ikke ekte maskinvare) |
| 6 | CONTROL (policy v2-styring, se §5.1) |

## 4. Autentisering

BLE-bonding beskytter radiolinken. I tillegg autentiserer appen seg mot gatewayen med en
forhåndsdelt nøkkel (PSK, 32 byte) som provisjoneres én gang over USB/seriell og lagres i
iOS Keychain og i ESP32 NVS (kryptert NVS når flash encryption er aktivert).

```
HELLO      : client_nonce (16 tilfeldige byte fra telefonen)
HELLO_ACK  : gw_nonce     (16 tilfeldige byte fra gatewayen, ny per forbindelse)
AUTH       : mac = HMAC-SHA256(PSK, "DCX1" || client_nonce || gw_nonce)[0..16]
```

Gatewayen sammenligner `mac` i konstant tid. Feil gir `AUTH_RESULT status=1` og frakobling etter
3 forsøk. Før autentisering aksepteres kun `HELLO` og `AUTH`. Sesjonen gjelder til frakobling.

Begrensning v1: meldinger etter auth har ikke egen MAC. Flagg-bit 3 er reservert for
per-melding-MAC i v2.

## 5. Sikkerhetspolicy (håndheves i både app og gateway)

Se `docs/sikkerhetspolicy.md`. Gatewayen er siste forsvarslinje: den sjekker hver `DIAG_REQUEST`
mot en hardkodet allowlist før noe sendes på CAN-bussen, uavhengig av hva appen har sjekket.

### 5.1 Styring (policy v2)

Appen sender bare en nøkkel fra `data/control_catalog.json`, aldri rå CAN-bytes. Gatewayen har sin
egen kompilerte kopi av katalogen (`dcx_control_catalog.c`, generert av `python3 -m dcxlab vectors`)
og bedømmer forespørselen med policy v2 mot egne målinger av bussen.

```
CONTROL_REQUEST (T→G)
corr           u16
confirm        u32   teller som appen øker for hver bekreftelse fra brukeren
confirmations  u8    bit 0 = brukeren har bekreftet at bilen står ute (motorvarmer)
id_len         u8    1–32
control_id     u8[id_len]  printbar ASCII 0x21–0x7E, nøkkel i control_catalog.json

CONTROL_RESULT (G→T)
corr           u16
status         u8    0 SENT, 1 POLICY_REJECTED, 2 PRECONDITION_FAILED, 3 WRONG_MODE, 4 BUS_ERROR
readback       i32   siste tillitsverdige verdi av katalogens readback-signal ×1000 (INT32_MIN = ukjent)
msg            u8[]  UTF-8, norsk forklaring, for eksempel "forutsetning ikke oppfylt: vehicle_speed er ikke målt"
```

Feil lengde, `id_len` utenfor 1–32 eller tegn utenfor 0x21–0x7E gir `ERROR INVALID_PAYLOAD`.

Gatewayen sjekker i denne rekkefølgen og sender bare når alt er oppfylt:

1. Gatewayen er i `DIAG_READ`. Ellers `WRONG_MODE`. Bare i `DIAG_READ` er HS-CAN i normal modus.
2. Ingen annen styring eller diagnose pågår. Ellers `BUS_ERROR` «opptatt».
3. `confirm` er større enn forrige godtatte verdi i økten. Hver verdi gjelder én gang, også når
   forespørselen blir avvist. Telleren nullstilles ved ny `HELLO` og ny tilkobling.
4. Policy v2 (`docs/sikkerhetspolicy.md`): katalog, metode, status, rammefakta, forutsetninger,
   bekreftelse og 2 s mellom to sendinger av samme funksjon. Forutsetninger bedømmes bare fra
   gatewayens egne bussmålinger som er yngre enn 1000 ms. Eldre verdier teller som «ikke målt».
   Simulatorprofilen brukes bare når målet er simulatoren. Mot bil og benk brukes bilprofilen.
5. Meldingen går på HS-CAN. MS-CAN er alltid listen-only i fastvaren, så styring der avvises.
6. Mot bil og benk: bussen har hatt trafikk de siste 2 s. Ellers `BUS_ERROR`, og ingenting sendes.

Status `PRECONDITION_FAILED` betyr at en eller flere forutsetninger ikke er oppfylt. Hver av dem står
i `msg`, skilt med `; `. Alle andre avvisninger gir `POLICY_REJECTED`. Repetisjoner sendes med
katalogens intervall. Bytter gatewayen modus underveis, avbrytes sendingen med `WRONG_MODE`
«avbrutt: modus endret». `SENT` kommer etter siste repetisjon.

Meldinger i `0x700`–`0x7FF`, 29-bit ID-er og meldinger over 8 byte kan aldri sendes som styring.
Sjekken ligger både i policyen og rett før sending.

Per i dag har ingen styrefunksjon en verifisert melding for bilen. Derfor avvises alt mot bilen.

## 6. STATUS-payload

```
battery_mv   u16   målt batterispenning (0 = ikke målt)
mode         u8
bus_state    u8    0 stopped, 1 running, 2 error-passive, 3 bus-off, 4 recovering
rx_frames    u32
tx_frames    u32
rx_errors    u16   TWAI RX error counter
tx_errors    u16   TWAI TX error counter
buffer_pct   u8    fyllingsgrad lokal loggbuffer
temp_c       i8    chip-temperatur (-128 = ukjent)
uptime_s     u32
log_records  u32   antall poster i lokal logg
```
Totalt 26 byte. Sendes hvert sekund når appen er tilkoblet og autentisert.

## 7. Flytkontroll og ytelse

- Gatewayen batcher CAN-rammer i `CAN_FRAMES` (maks det som passer i én BLE-ramme) hvert 50. ms.
- Ved for høy busbelastning sender gatewayen kun rammer som matcher `FILTER_SET`, og teller
  droppede rammer i `STATUS`.
- `ACK_REQ` brukes for kontrollmeldinger (`MODE_SET`, `FILTER_SET`). Datastrømmer ackes ikke.

## 8. Versjonering

`version` i hver ramme og `proto_ver` i HELLO. Mottaker avviser ukjent hovedversjon. Nye
meldingstyper legges til uten å endre versjon; ukjente typer gir `ERROR UNSUPPORTED_TYPE`.
