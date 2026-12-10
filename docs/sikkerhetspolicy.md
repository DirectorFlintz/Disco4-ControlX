# Sikkerhetspolicy – Discovery Control X

Prinsipp: **forskningsmiljøet er bredt og eksperimentelt, kommunikasjon med den virkelige bilen
er bevisst, verifisert og kontrollert.** Policyen er kode, ikke bare tekst. Den håndheves tre
steder, uavhengig av hverandre:

1. `DiagnosticPolicy` i appen (Swift, `DCXCore/Policy`).
2. `dcx_policy.c` i ESP32-gatewayen – siste forsvarslinje før CAN-bussen.
3. `dcxlab/policy.py` i forskningslaben (samme regler, brukes til testing og fuzzing).

Alle tre testes mot de samme testvektorene (`spec/test-vectors/policy_v1.json`).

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

## AI-modellen

Språkmodellen genererer aldri bytes som sendes til bilen. Den kan foreslå å kjøre en
**forhåndsdefinert** leseoperasjon fra katalogen, som brukeren må bekrefte, og som uansett går
gjennom policyen over.

## Elektrisk

- Aldri ESP32 direkte på CAN-ledningene: alltid transceiver, sikring og transientvern.
- Permanent installasjon tas ikke i bruk før hvilestrøm, dvaleatferd og vern er målt og
  dokumentert (`hardware/benktest.md`).
