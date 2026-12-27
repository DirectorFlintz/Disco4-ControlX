# Sikkerhetspolicy – Discovery Control X

Prinsipp: **forskningsmiljøet er bredt og eksperimentelt, kommunikasjon med den virkelige bilen
er bevisst, verifisert og kontrollert.** Policyen er kode, ikke bare tekst. Den håndheves tre
steder, uavhengig av hverandre:

1. `DiagnosticPolicy` i appen (Swift, `DCXCore/Policy`).
2. `dcx_policy.c` i ESP32-gatewayen – siste forsvarslinje før CAN-bussen.
3. `dcxlab/policy.py` i forskningslaben (samme regler, brukes til testing og fuzzing).

Alle tre testes mot de samme testvektorene (`spec/test-vectors/policy_v1.json`).

Styring av komfortfunksjoner følger en egen, strengere policy (v2, se under). Den endrer ikke
noe i reglene for diagnoseforespørsler.

## Operasjonsnivåer

| Nivå | Navn | Hva | Mot bil i fase 1 |
|---|---|---|---|
| L0 | Passiv observasjon | Mottak av eksisterende trafikk. TWAI listen-only, ingen TX. | Tillatt etter benktest |
| L1 | Standard diagnostisk lesing | OBD-II modus `01 02 03 06 07 09 0A` | Tillatt |
| L2 | Produsentspesifikk lesing | UDS `22` (ReadDataByIdentifier), `19` (ReadDTCInformation, kun lesende subfunksjoner), `3E 80` (TesterPresent uten svar), `10 01` (tilbake til default session) | Kun mot verifiserte moduladresser |
| L3 | Autoriserte serviceoperasjoner | Sletting av DTC, rutiner, adaptasjoner, kalibrering | **Blokkert.** Utføres med godkjent verktøy (SDD/Pathfinder/IIDTool) etter dokumentert prosedyre |
| L4 | Konfigurasjonsforskning | Offline analyse av autoriserte CCF-eksporter | Kun offline. Aldri skriving til bil |

## Alltid blokkert mot bil

| Tjeneste | Hvorfor |
|---|---|
| OBD `04` Clear DTC | Sletter feilkoder og readiness. L3. |
| OBD `08` Control of on-board system | Aktuatorstyring. |
| UDS `10` med annet enn `01` | Endrer sesjon (extended/programming). |
| UDS `11` ECUReset | Kan resette moduler mens bilen er i bruk. |
| UDS `14` ClearDiagnosticInformation | L3. |
| UDS `23` / `3D` Read/WriteMemoryByAddress | Direkte minnetilgang. |
| UDS `27` SecurityAccess | Tilgangsbeskyttelse skal ikke omgås. |
| UDS `28` CommunicationControl | Kan stoppe kommunikasjon på bussen. |
| UDS `2E` WriteDataByIdentifier | Skriving av konfigurasjon. |
| UDS `2F` InputOutputControlByIdentifier | Aktuatorstyring. |
| UDS `31` RoutineControl | Rutiner (regenerering, kalibrering osv.). L3. |
| UDS `34`–`37` Request Download/Upload/Transfer | Flashing. |
| UDS `85` ControlDTCSetting | Skrur av feilregistrering. |
| Alt annet ukjent | Default deny. |

`19`-subfunksjoner som er tillatt: `01` (antall DTC etter maske), `02` (DTC etter statusmaske),
`03` (snapshot-identifikasjon), `04` (snapshot-data), `06` (extended data), `0A` (støttede DTC).

## Adresse-allowlist

- Funksjonell OBD: `0x7DF` → svar `0x7E8`–`0x7EF`.
- Fysisk OBD/UDS: `0x7E0`–`0x7E7` → `0x7E8`–`0x7EF`.
- Produsentspesifikke moduladresser legges til **kun** når de er verifisert (kildehenvisning +
  passiv observasjon av godkjent verktøy, eller offisiell dokumentasjon). Se
  `data/ecu_matrix.json`, feltet `verification`.

## Simulator vs. bil

`Target.simulator` og `Target.benchBus` (isolert testbenk uten bil) tillater alle tjenester,
inkludert fuzzing. `Target.vehicle` bruker tabellen over. Gatewayen vet ikke selv om den sitter
i en bil, så den håndhever alltid bil-policyen. Testbenk-firmware bygges med eget flagg
(`CONFIG_DCX_BENCH_BUILD`) og nekter å starte hvis den ser trafikk som ligner en bil
(mer enn 20 ulike CAN-ID-er i løpet av 2 s).

Labben kan koble seg til ekte maskinvare på benk med en CANable over slcan
(`dcxlab/slcan.py`, kommandoen `python3 -m dcxlab bench`). Det er den eneste koden i labben
som rører en fysisk buss. Broen er isolert fra gateway- og bil-policyen, åpner i listen-only
som standard, og nekter å sende (`PermissionError`) til du gir `--bench-ack`. Da skriver den en
tydelig advarsel. Den sender bare 11-bit standardrammer på maks 8 byte. Koble den aldri til en bil.

## Policy v2: styring av komfortfunksjoner

Eieren ønsker å styre luftfjæringshøyde, vinduer, lys og motorvarmer fra appen. Policy v2 tillater
dette bare på én måte: **DCX sender den samme meldingen som bilens egen bryter sender**, og bilens
egne sperrer bestemmer resten. DCX styrer aldri motorer, ventiler eller moduler direkte.

Kode: `lab/dcxlab/control_policy.py` (referanse), `DCXCore/Policy/ControlPolicy.swift` og
`dcx_control.c` i gatewayen. Katalog: `data/control_catalog.json`. Gatewayen har en generert kopi
(`dcx_control_catalog.c`). En test feiler hvis kopien ikke stemmer med JSON-filene.
Testvektorer: `spec/test-vectors/control_policy_v2.json`. De passerer i Python, C og Swift.

Appen sender bare en nøkkel til gatewayen (`CONTROL_REQUEST`, `spec/dcx-link-v1.md` §5.1).
Gatewayen sjekker alt på nytt med egne bussmålinger før den sender. Den krever `DIAG_READ`, en ny
bekreftelse fra deg for hver sending og målinger som er yngre enn 1 sekund. Den sender bare på
HS-CAN, og aldri når bussen er stille. MS-CAN er alltid bare lytting i fastvaren.

En styremelding sendes bare når **alle** disse er oppfylt:

1. Funksjonen står i katalogen og ikke i listen over avviste funksjoner.
2. Metoden er `driver_request`: en bryter-melding tatt opp fra denne bilen.
3. Status er høy nok. Mot bilen kreves `vehicle_verified`, mot benk `bench_verified`.
   Simulatoren godtar alle funksjoner som har en simulatormelding.
4. Meldingen er en vanlig 11-bit dataramme utenfor diagnoseområdet `0x700`–`0x7FF`, maks 8 byte,
   1–10 repetisjoner med minst 20 ms mellomrom.
5. Opptaket viser at meldingen **ikke har teller eller sjekksum**, og at **ingen annen modul sender
   samme ID** (feltene `counter_or_checksum` og `other_sender` må være `false`). Mangler feltene,
   sendes ingenting. En kopi av en melding med teller blir trolig avvist eller gir feilkoder. To
   sendere på samme ID gir bitfeil og kan sette den ekte modulen i bus-off (rapport 03 §5).
6. Alle forutsetninger er oppfylt, målt med signaler som er verifisert på bilen. Typiske
   forutsetninger: bilen står stille, girvelger i P, parkeringsbrems på. Ukjente eller
   uverifiserte signaler teller som «ikke oppfylt».
7. Du har bekreftet handlingen i appen, og samme funksjon ble ikke sendt de siste 2 sekundene.

Status for en styrefunksjon går i denne rekkefølgen:
`research` → `unrecorded` → `recorded` → `bench_verified` → `vehicle_verified`.
Å flytte en funksjon til `vehicle_verified` krever et loggført eksperiment med opptak før og etter,
og en tilbakelesing som viser at bilen gjorde det den skulle.

### Avvist i policy v2

| Funksjon | Hvorfor |
|---|---|
| Holde bilen hevet eller senket over bilens fartsgrenser | Bilen endrer høyde med fart for stabilitet. Å overstyre det øker faren for velt. |
| Direkte styring av motorer og ventiler (UDS `2F`, OBD `08`) | Går utenom bilens egne sperrer, for eksempel klemsikring på vinduer. |
| Fri endring av verdier i moduler (UDS `2E`, CCF) | Krever SecurityAccess, kan gjøre moduler ubrukelige og slå av sikkerhetssystemer. Bruk IIDTool. |
| Låser, nøkler og startsperre | Tilgangsbeskyttelse skal ikke omgås. |
| Kollisjonsputer, bremser og styring | Sikkerhetskritiske systemer. |

### Særregler

- **Automatisk tilgangshøyde** er av som standard. Den utløses én gang hver gang DCX ser bilen gå fra
  kjøring til parkert (fart 0, P og parkeringsbrems), målt med verifiserte signaler. Slår du den på mens
  bilen allerede står parkert, skjer ingenting før neste parkering. Manglende signaler teller ikke som kjøring. På bilen skal logikken ligge i gatewayen,
  fordi iOS ikke kjører apper pålitelig i bakgrunnen.
- **Motorvarmer** krever at du bekrefter at bilen står ute (kullos). Stopp skal alltid være tillatt
  når metoden er på plass.
- **Sette bilen i vater**: ingen kjent fabrikkfunksjon. Ingen implementasjon før metoden er
  dokumentert, og bare når bilen står stille.
- **Signalverdier fra simulatoren** merkes «Simulert» og brukes aldri som forutsetning mot bilen.
  Simulatorens syntetiske ID-er ligger i `0x6A0`–`0x6F3`, utenfor alle ID-er som er publisert for
  søskenbiler. En test sjekker dette.
- **Kandidat-ID-er fra søskenbiler** (`vehicle_candidates` i signalkatalogen) er alltid hypoteser for
  D4. De vises som hint i «Finn signal», men dekodes aldri og sendes aldri.
- **Chassissignaler** (fart, akselerasjon, rattvinkel, gir, parkeringsbrems) sendes aldri. Luftfjæringen
  bruker dem til å velge høyde, og falske verdier kan gi feil høyde i feil fart.

## AI-modellen

Språkmodellen genererer aldri bytes som sendes til bilen. Den kan foreslå å kjøre en
**forhåndsdefinert** leseoperasjon fra katalogen, som brukeren må bekrefte, og som uansett går
gjennom policyen over.

## Elektrisk

- Aldri ESP32 direkte på CAN-ledningene: alltid transceiver, sikring og transientvern.
- Bare ESP32-C6 kan bygges for bilen. Klassisk ESP32 kan sende dominante feilbiter i listen-only (feil i brikken), så den er bare for benk. Fastvaren stopper et bilbygg for andre brikker.
- Permanent installasjon tas ikke i bruk før hvilestrøm, dvaleatferd og vern er målt og
  dokumentert (`hardware/benktest.md`).
