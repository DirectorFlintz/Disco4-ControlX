# 01 – Kjøretøydiagnostikk: Land Rover Discovery 4 (L319), 2016, 3.0 TDV6 (306DT)

Prosjekt: Discovery Control X (hobbyprosjekt, egen bil)
Bil: Discovery 4 / L319, MY2016, 3.0 TDV6 diesel (motorkode 306DT), EU/Norge, LHD, 4WD
Researchdato: 2026-12-10
Status: Desk research. Ingenting her er ennå verifisert mot den faktiske bilen.

## Verifikasjonsnivåer

| Merke | Betydning |
| --- | --- |
| **DOKUMENTERT** | Primærkilde eller offisiell kilde (JLR-dokument, JLR-koblingsskjema, produsentens egen dokumentasjon, standardens datablad). |
| **SANNSYNLIG** | Flere troverdige sekundærkilder er enige, eller en primærkilde for nært beslektet modell/år pluss uavhengig støtte. |
| **HYPOTESE** | Én forumkilde, én hobbykilde, eller en slutning som ikke er bekreftet. |
| **UKJENT** | Ikke funnet. |

Viktig om modellår: Mange kilder gjelder Discovery 3 (L319 2005–2009), US LR4, Freelander 2 (L359) eller Range Rover. Hver slik kilde er merket med hvilken modell den gjelder, og hvor langt den trolig kan overføres til en 2016 D4 TDV6.

---

## Sammendrag

- **To CAN-busser på OBD-kontakten.** HS CAN (high speed) på pinne 6 (H) og 14 (L). MS CAN (medium speed) på pinne 3 (H) og 11 (L). I tillegg går en egen CCP CAN fra pinne 12/13 direkte til motorstyringen (ECM). **DOKUMENTERT for D4 MY2011** (JLR-koblingsskjema), **SANNSYNLIG for MY2016**.
- **Bitrater.** HS CAN 500 kbit/s, MS CAN 125 kbit/s, MOST (fiberoptisk ring for infotainment) ca. 24 Mbit/s, LIN 9,6 kbit/s. **DOKUMENTERT for D3** (JLR workshop manual), **SANNSYNLIG for D4**.
- **Gateway.** Instrumentkluster (IPC) og sentral koblingsboks (CJB, med BCM) er koblet til både HS og MS CAN i D4 MY2011-skjemaet (**DOKUMENTERT**). At de bridger meldinger er en **HYPOTESE**. En egen "GateWay Module" (GWM) finnes på i det minste noen 2014MY LR4 med dual battery (**DOKUMENTERT**, JLR-bulletin SGI14-44). Hvor GWM sitter og hvilke busser den kobler, er **UKJENT**.
- **Protokoll.** EOBD (SAE J1979-modi) over ISO 15765-4, 11-bit ID, 500 kbit/s på ECM: **SANNSYNLIG**. Produsentspesifikk diagnose er UDS (ISO 14229) over ISO-TP (ISO 15765-2) med 11-bit fysisk adressering og respons-ID = request-ID + 8: **SANNSYNLIG** for HS-moduler. Ingen kilde for KWP2000-on-CAN på D4: **UKJENT**.
- **Diagnose-ID-er funnet (2016 LR4, 3.0 bensin, US – samme modell og år, annen motor og marked).** ECM 0x7E0/0x7E8, TCM 0x7E1/0x7E9, ABS 0x760/0x768 og lys/AFS (HCM) 0x734/0x73C er **SANNSYNLIG**, fordi de stemmer med en uavhengig Freelander 2-liste. Luftfjæring (EAS) 0x7D3/0x7DB, girvelger 0x732/0x73A og bakre differensial 0x795/0x79D er **HYPOTESE**. Fem andre ID-par svarer, men er ikke identifisert. Ingen ID-er for MS CAN-moduler på D4 er funnet.
- **GAP IIDTool (BT/Pro).** Dekker "L319-10" (alle D4 + RRS 2010–2013). Viktigste funksjoner: feilkoder alle systemer, live data, høydejustering og kalibrering av luftfjæring, EAS-servicerutiner, EPB-servicemodus, servicereset, batteribytte-reset, CCF-redigering, ECU-flash av IPC/TCM. Bruker "Bluetooth Smart" (BLE) mot appen IIDControl (iOS 13+). **DOKUMENTERT** (GAP).
- **JLR-verktøy.** JLR sier at TOPIx Cloud dekker Discovery/RR/RRS fra 17MY, og at SDD brukes for alle andre biler. Pathfinder er ikke lenger godkjent. En 2016 D4 bruker altså SDD. **DOKUMENTERT** (TOPIx FAQ).
- **Adaptere for iOS.** OBDLink CX: BLE 5.1, iOS, raw CAN (ISO 11898), men ingen MS-CAN nevnt. OBDLink MX+: Bluetooth Classic (v3.0), iOS, støtter Ford MS-CAN på pinne 3/11 (samme pinner som D4 MS CAN). Ingen av de fire undersøkte adapterne har dokumentert både BLE og MS-CAN. Det er den viktigste maskinvarebegrensningen for prosjektet.

---

## 1. Nettverksarkitektur (D4 MY2014–2016)

### 1.1 Busser og bitrater

| Buss | Bitrate | Bruk | OBD-pinner | Verifikasjon |
| --- | --- | --- | --- | --- |
| HS CAN | 500 kbit/s | Drivlinje og chassis (motor, gir, ABS, luftfjæring, differensial m.m.) | 6 (H), 14 (L) | Pinner: DOKUMENTERT (D4 MY2011). Bitrate: DOKUMENTERT for D3, SANNSYNLIG for D4 |
| MS CAN | 125 kbit/s | Karosseri og komfort (dører, klima, parkeringshjelp, keyless m.m.) | 3 (H), 11 (L) | Pinner: DOKUMENTERT (D4 MY2011). Bitrate: DOKUMENTERT for D3, SANNSYNLIG for D4 |
| CCP CAN | UKJENT | CAN Calibration Protocol, direkte til ECM | 12, 13 | Pinner: DOKUMENTERT (D4 MY2011). Formål utover navnet: HYPOTESE |
| MOST | ca. 24 Mbit/s | Fiberoptisk ring for lyd/infotainment | Ingen | DOKUMENTERT for D3, SANNSYNLIG for D4 |
| LIN | 9,6 kbit/s | Lokale underbusser (f.eks. AFS-lykter, start/stop-bryter, takluke, batteriovervåking) | Ingen | Bitrate: DOKUMENTERT for D3. LIN-forbindelser: DOKUMENTERT i D4 MY2011-skjema |

Kilder:
- JLR workshop manual LR3 (Discovery 3), seksjon 418-00 Module Communications Network: HS CAN 500 kbit/s, MS CAN 125 kbit/s, MOST 24 Mbit/s, GVIF, LIN 9,6 kbit/s, ISO 11898. Gjelder D3. Trolig overførbart til D4 fordi CAN-arkitekturen er videreført. https://workshop-manuals.com/landrover/lr3/418-00_module_communications_network/description_and_operation/page_2627/
- JLR elektrisk bibliotek "DISCOVERY 4 – LR4 (LHD/RHD) MY2011, VIN 551545 >", seksjon 418-00 (CAN bus medium speed, CAN bus high speed, MOST, Diagnostic socket). Gjelder D4 MY2011. https://www.disco3.co.uk/gallery/albums/userpics/51608/L319_Discovery_4_MY2011_Electric_Diagram_EN_All_Engines_VIN_551545_-.pdf
- Forumbruker på disco3.co.uk (2010) beskriver 500 kbit/s HS og 125 kbit/s MS på "våre biler" (D3/FL2-kontekst). Sekundærkilde. https://www.disco3.co.uk/forum/topic102801.html

### 1.2 Diagnosekontakt (V100, kontakt C0040), D4 MY2011 LHD – **DOKUMENTERT for MY2011**

| Pinne | Signal | Kobling i skjemaet |
| --- | --- | --- |
| 1 | UKJENT funksjon | Leder (LGR) til "Relay-Transit" (R275). Funksjon: HYPOTESE (transportmodus) |
| 3 | MS CAN H | MS CAN-nettet |
| 4 | Jord | GND |
| 5 | Signaljord | GND |
| 6 | HS CAN H | HS CAN-nettet |
| 8 | UKJENT funksjon | Leder (GW) til TCM og ventilhus (D306). Ikke beskrevet |
| 9 | UKJENT funksjon | Leder til ABS-modul (D277), C0506L-17. Ikke beskrevet |
| 11 | MS CAN L | MS CAN-nettet |
| 12 | CCP CAN + | ECM (D131) C0635L-54 |
| 13 | CCP CAN − | ECM (D131) C0635L-41 |
| 14 | HS CAN L | HS CAN-nettet |
| 16 | Batteri + | Sikring 66P, 5 A, i CJB (P101) |

Kilde: D4 MY2011 elektrisk bibliotek (lenke over). Samme CCP CAN-kobling vises for bensinmotoren (FPDM "CCP CAN +/−"). Pinnetilordningen for 3/11 og 6/14 stemmer med D3-skjemaer (D3 RHD: https://disco3.co.uk/gallery/albums/userpics/10686/communications_network~0.pdf og D3 MY09 LHD: https://www.disco3.co.uk/gallery/albums/userpics/59582/418-00_-_MODULE_COMMUNICATIONS_NETWORK.pdf).

GAP skriver at deres nyeste G4-verktøy krever adapter eller ombygging på D4 2010–2016, der ledningene i posisjon 12 og 13 isoleres. GAP skriver at pinnene "not used by any diagnostic tools". Dette bekrefter at D4 har noe på pinne 12/13 som kolliderer med nyere JLR-diagnose (DoIP). **DOKUMENTERT** (GAP). https://www.gap-diagnostic.com/products/iidtool/ og https://www.gap-diagnostic.com/shop/2016-adapter-for-iidtool-g4/

### 1.3 Moduler per buss (D4 MY2011 LHD) – **DOKUMENTERT for MY2011, SANNSYNLIG for MY2016**

**HS CAN:** sentral koblingsboks (CJB, P101), ABS-modul (D277), ECM (D131, med termineringsmotstand i noen varianter), transfer box control module (D204), AFS control module (D276), TCM og ventilhus (D306), styrevinkelsensor (T274), instrumentkluster (D107), rattlåsmodul (D401), bakre differensial-modul (D283), luftfjæringsmodul (D199), parkeringsbremsmodul (D278, med termineringsmotstand), seteoppsittsmodul (D274), RCM/airbag (D171), midtkonsollens bryterpanel (S350) og Terrain Response-bryter (S380). Varianter med ACC (adaptiv cruise) finnes.

**MS CAN:** sentral koblingsboks (P101, med termineringsmotstand), BCM (D207), drivstoffdrevet tilleggsvarmer (H115, diesel), bryterpanel midt i dashbordet (S425), audio head unit (D282), integrert kontrollpanel nedre (D472), klimamodul (D243), diagnosekontakt pinne 3/11, instrumentkluster (D107, med termineringsmotstand), passasjerdørmodul (D254), førerdørmodul (D253), minnemodul (D119), kameramodul (D454), keyless-modul (D374), elektrokrom speil (B179), parkeringshjelpmodul (D184).

**MOST:** audio head unit (D282), forsterker (F142), berøringsskjerm, bakseteunderholdning m.fl.

Kilde: D4 MY2011 elektrisk bibliotek (lenke over).

Overførbarhet til MY2016: En erfaren forumbruker skriver at koblingsskjemaene for MY2012–MY2016 er like ("GEN2.1"), bortsett fra XS/GS uten MOST, og at MY2014 har samme ledningsnett med en maskinvareoppgradering i 2013. **HYPOTESE** (én forumkilde). https://disco3.co.uk/forum/topic175320.html

Kjent endring rundt MY2014: JLR-bulletin SGI14-44 nevner 2014MY LR4 med "Dual Battery Junction Box (DBJB)" og hjelpebatteri. Start/stop-relatert maskinvare er altså lagt til. **DOKUMENTERT**. https://static.nhtsa.gov/odi/tsbs/2014/SB-10064812-6903.pdf

### 1.4 Gateway

- IPC (D107) og CJB (P101) er koblet til både HS og MS CAN i D4 MY2011. **DOKUMENTERT**. At de videresender meldinger mellom bussene: **HYPOTESE**.
- JLR workshop manual for Range Rover (L322, "LM") sier at instrumentklusteret er gateway mellom HS og MS CAN. Gjelder en annen modell. https://workshop-manuals.com/landrover/range_rover_(lm)/v8-4.4l/body_and_frame/body_control_systems/system_information/diagrams/page_6798/
- JLR service action Q406 / bulletin SGI14-44 (27.10.2014): et begrenset antall 2014MY LR4 (L319, VIN EA699716–EA726592) med DBJB lagrer feilkodene B1404-13 og B1479-72 "in the GateWay Module". Løsning: "Configure GateWay module". **DOKUMENTERT** at en diagnoserbar GWM finnes på disse 2014MY LR4. https://static.nhtsa.gov/odi/tsbs/2014/SB-10064812-6903.pdf
- GAP sin funksjonstabell for "L319 – Discovery 4 / LR4" lister "GWM – Gateway module" (feilkoder les/slett). Tabellen er en union for hele plattformen (inkl. RRS L320) og merket som under arbeid. **HYPOTESE** for 2016 TDV6. https://www.gap-diagnostic.com/products/iidtool/
- En forumbruker viser en feilkodeliste fra en 2014 D4 med "GWM – Gateway module". **HYPOTESE**. https://www.disco3.co.uk/forum/topic191301-15.html
- Merk: SDD-utgivelse DVD139-04 (9/2014) har en GWM-programvareoppdatering, men den gjelder L405, L494 og L538, ikke L319. https://static.nhtsa.gov/odi/tsbs/2014/MC-10213987-9999.pdf

Konklusjon: MY2014–2016 D4 har trolig en GWM i tillegg til IPC/CJB med dobbel busstilkobling (**SANNSYNLIG**). Fysisk plassering, hvilke busser den kobler, og om den filtrerer trafikk mot OBD-kontakten, er **UKJENT**.

---

## 2. Diagnoseprotokoller

| Område | Funn | Verifikasjon |
| --- | --- | --- |
| Lovpålagt EOBD (ECM) | SAE J1979/ISO 15031-5-tjenester over ISO 15765-4. Funksjonell request på 0x7DF, svar på 0x7E8–0x7EF. ECM svarer på 0x7E8 ved fysisk request 0x7E0. | Standard: SANNSYNLIG (sekundærkilde: https://en.wikipedia.org/wiki/OBD-II_PIDs). ECM 0x7E0/0x7E8 sett på 2016 LR4 (bensin): SANNSYNLIG for TDV6 |
| Transportlag | ISO-TP (ISO 15765-2), 11-bit CAN-ID på HS CAN. Alle observerte par på 2016 LR4 følger mønsteret respons = request + 8. | SANNSYNLIG (https://github.com/mwvolo/Land-Rover-LR4 + FL2-liste i https://www.disco3.co.uk/forum/topic102801.html) |
| Produsentspesifikk diagnose på HS-moduler | UDS (ISO 14229). 2016 LR4-kilden bruker tjeneste 0x22 (ReadDataByIdentifier), standard-DID-er 0xF18C (serienummer) og 0xF191 (delenummer), og 0x10 03 (extended session). Moduler svarer med negativ respons NRC 0x31 (requestOutOfRange). | SANNSYNLIG for HS-moduler (én kilde på samme modell/år, men UDS-format er entydig) |
| Session-krav | 36 produsent-DID-er på ECM (bensin) svarte bare etter 0x10 03 (extended diagnostic session). | HYPOTESE for TDV6 |
| DID-aliaser | På 2016 LR4 (bensin) kan Mode 01 PID xx også leses som UDS DID 0xF4xx (f.eks. 0x22 F4 0C = turtall). ECM-ens egne DID-er ligger med offset +0x300, TCM og differensial +0x1000. | HYPOTESE for TDV6 |
| MS CAN-moduler | Ingen D4-kilde for adresser eller protokoll. Trolig UDS som på HS. | HYPOTESE |
| KWP2000-on-CAN | Ingen kilde funnet for D4. | UKJENT |
| Discovery 3 (annen modell) | Forumbruker mener D3 bruker 29-bit "normal fixed" adressering 0x18DA<mål><kilde> med tester 0xF1 (f.eks. motor 0x10 → 0x18DA10F1). Basert på studier, ikke målt. Gjelder **ikke** D4 uten verifisering. | HYPOTESE (D3) |

En forumbruker (2010) hevder at alle JLR-biler følger ISO 14229 og ISO 15765. **HYPOTESE**. https://www.disco3.co.uk/forum/topic102801.html

---

## 3. ECU-liste med diagnose-ID-er

Maskinlesbar versjon: `ecu_findings.json` i samme mappe. Feltet `verification` gjelder ID-tilordningen når ID-er er oppgitt, ellers modulens busstilhørighet.

### 3.1 Bekreftede eller sannsynlige ID-er

Hovedkilde: OBDb signalsett for 2016 LR4 (3.0 kompressor-V6 bensin AJ126, ZF 8HP70, US). Basert på ca. 13 millioner loggede request/response-par fra én bil. Samme modell og modellår som prosjektbilen, men annen motor og annet marked. https://github.com/mwvolo/Land-Rover-LR4 (fork av https://github.com/OBDb/Land-Rover-LR4)

Støttekilde: Liste over diagnose-ID-er for Freelander 2 (L359) fra en forumbruker. Annen modell, men samme JLR-generasjon og samme ID-mønster. https://www.disco3.co.uk/forum/topic102801.html

| Request | Respons | Modul (2016 LR4-kilden) | FL2-liste | Verifikasjon for D4 TDV6 |
| --- | --- | --- | --- | --- |
| 0x7E0 | 0x7E8 | Motor (ECM) | Engine | SANNSYNLIG (også standard ISO 15765-4) |
| 0x7E1 | 0x7E9 | Girkasse (TCM) | Gearbox | SANNSYNLIG |
| 0x760 | 0x768 | ABS/brems ("probable", via delenummer) | ABS | SANNSYNLIG |
| 0x734 | 0x73C | Headlamp control module (HCM/AFS), Hella 14C243 | Light Control | SANNSYNLIG |
| 0x7D3 | 0x7DB | Luftfjæring (EAS), lufttrykk per hjørne | – | HYPOTESE (sterke data, én kilde) |
| 0x732 | 0x73A | Girvelger | – | HYPOTESE |
| 0x795 | 0x79D | Bakre differensial | Haldex | HYPOTESE |
| 0x761 | 0x769 | "Body / instrument" (uklart) | – | HYPOTESE |
| 0x726 | 0x72E | Uidentifisert, returnerer VIN | Central Junction Box | HYPOTESE (kandidat: CJB/BCM) |
| 0x737 | 0x73F | Uidentifisert | Airbag | HYPOTESE (kandidat: RCM) |
| 0x792 | 0x79A | Uidentifisert, svarer på DID-er 0x2A3x | Terrain Response | HYPOTESE (kandidat: Terrain Response) |
| 0x797 | 0x79F | Uidentifisert | Steering Angle Sensor | HYPOTESE (kandidat: SASM) |
| 0x716 | 0x71E | Uidentifisert | – | UKJENT |

Forbehold:
- Diesel-ECM (306DT) er en annen styreenhet enn bensin-ECM. Adressen 0x7E0 er standard for ECM, men produsent-DID-er og skalering kan være helt forskjellige.
- Kilden når trolig bare moduler som svarer via HS CAN på pinne 6/14. MS CAN-moduler er ikke med.
- Kandidat-tilordningene i tabellen er slutninger fra FL2-listen. De er ikke ført inn som ID-er på D4-modulene i JSON-filen.

### 3.2 Moduler uten funnet ID

FL2-listen gir disse MS CAN-adressene for **Freelander 2**: Instruments 0x720, HVAC 0x733, Parking Aid 0x736, Drivers Door 0x740, Passenger Door 0x741, Drivers Seat 0x744, Radio 0x784, Trailer 0x791, FFBH 0x7E3. Ingen av disse er bekreftet på D4. **HYPOTESE** for D4. Bruk dem bare som utgangspunkt for en read-only skanning.

Fullstendig modulliste (fra D4 MY2011-skjemaet og GAP-tabellen) står i JSON-filen med `request_id: null`.

---

## 4. Standard OBD-II/EOBD for Euro 5 diesel

### 4.1 Tjenester (modi) – kilde: https://en.wikipedia.org/wiki/OBD-II_PIDs (SANNSYNLIG; standarden ISO 15031-5/SAE J1979 er betalingsbelagt)

| Mode | Innhold |
| --- | --- |
| 01 | Live data (PID-er) |
| 02 | Freeze frame |
| 03 | Lagrede utslippsrelaterte feilkoder |
| 04 | Slett feilkoder og lagrede verdier |
| 05 | O2-sensortester (kun ikke-CAN) |
| 06 | Testresultater for overvåkede systemer |
| 07 | Ventende feilkoder |
| 08 | Styring av komponent/system |
| 09 | Kjøretøyinformasjon (VIN, kalibrerings-ID) |
| 0A | Permanente feilkoder |

### 4.2 Diesel-relevante standard-PID-er (Mode 01)

| PID | Innhold |
| --- | --- |
| 2C / 2D | Commanded EGR / EGR Error |
| 69 | Actual EGR, commanded EGR og EGR error |
| 6A | Commanded diesel intake air flow control |
| 6B | EGR-temperatur |
| 70 | Boost pressure control |
| 71 | Variable Geometry Turbo (VGT) control |
| 73 | Eksostrykk |
| 74 | Turbo-turtall |
| 78 / 79 | Eksostemperatur (EGT) bank 1 / bank 2 |
| 7A / 7B | DPF bank 1 / bank 2 (bl.a. differansetrykk) |
| 7C | DPF-temperatur |
| 7F | Motorens driftstid |
| 83 | NOx-sensor |
| 8B | Diesel aftertreatment |

Hvilke av disse 306DT-ECM-en faktisk støtter, er **UKJENT**. Svaret ligger i støttebitmaskene (Mode 01 PID 00, 20, 40, 60, 80, A0). På 2016 LR4 (bensin) leste OBDb-prosjektet støttebitmasken og fant flere PID-er enn de brukte. Metoden er god, men resultatet gjelder ikke diesel.

### 4.3 DPF- og sotdata: standard eller produsentspesifikt

- GAP lister disse live-verdiene for "PCM – Engine Diesel 3.0L" på L319-plattformen: DPF Diff Pressure Sensor (V), **DPF Remaining Volume**, EGT B1 S1–S3 og B2 S1–S2, eksosmanifoldtrykk, oljekvalitet/"fuel dilution factor inferred", målt oljenivå, beregnet oljevolum, rail pressure, EGR-posisjon og "water in fuel occurrences". Styring: commanded EGR B1/B2 og commanded boost actuator. **DOKUMENTERT** at IIDTool leser disse. At de er produsentspesifikke (Mode 0x22), er **SANNSYNLIG**, men ikke bevist. https://www.gap-diagnostic.com/products/iidtool/
- Ingen offentlig kilde med DID-adresse og skalering for sotmengde på TDV6 er funnet. **UKJENT**.
- IIDTool-manualen V21 advarer: på biler med DPF nullstiller IPC service-reset også motorens oljetellere, som påvirker regenerering. **DOKUMENTERT**. https://www.fullfatrr.com/gallery/albums/userpics/10672/IIDToolV3.00.pdf
- Tvungen DPF-regenerering: ikke med i IIDTool-manual V21. Senere manualer og forum nevner "DPF Dynamic Regeneration". Om den gjelder L319-10, er ikke bekreftet. **HYPOTESE**. https://www.manualslib.com/manual/3358598/Gap-Diagnostic-Iidtool-Pro-G3.html , https://www.fullfatrr.com/forum/post607383.html , https://www.disco3.co.uk/forum/topic180451.html

---

## 5. GAP IIDTool (BT / Pro) for D4 2010–2016

### 5.1 Grunnfakta – **DOKUMENTERT** (GAP)

- GAP grupperer biler med likt elektrisk system under én prosjektkode. "L319-04" = D3 2004–2009 og RRS 2005–2009. "L319-10" = alle Discovery 4 og RRS 2010–2013. Kilde: IIDTool-manual V21, firmware V3.0. https://www.fullfatrr.com/gallery/albums/userpics/10672/IIDToolV3.00.pdf (speil: https://media.disco3.co.uk/gallery/albums/userpics/11480/IIDToolV3_00-Beta.pdf)
- IIDTool BT og Pro har en "Bluetooth Smart"-sender (BLE) og brukes med appen IIDControl. Manualen oppgir maks 8 live-verdier og 16 samples/s totalt, delt på antall verdier.
- IIDControl krever iOS/iPadOS 13.0 eller nyere. Android krever BT 4.0 og Android 8+. https://www.gap-diagnostic.com/products/iidtool/
- IIDTool BT inkluderer én VIN-lisens (maks 8 ekstra). Pro er ulåst. Oppdateringsabonnement for Pro: 500 GBP per år. https://www.gap-diagnostic.com/products/iidtool/
- G3 og G4: G4 har DoIP-maskinvare. På D4 2010–2016 trenger G4 en adapter som isolerer pinne 12 og 13. https://www.gap-diagnostic.com/shop/iidtool-bt/ og https://www.gap-diagnostic.com/shop/2016-adapter-for-iidtool-g4/
- Lisensnivåer: "Full diagnostic" (feilkoder, live data, aktuatortest, service/test unntatt nøkkelprogrammering) og "Advanced" (kalibrering, høyde, CCF-redigering, ECU-flash, ECU-info, backup/restore). Advanced er VIN-låst på BT. Første tilkobling tar automatisk backup av CCF.
- Offentlig API eller SDK for tredjepartsapper mot IIDTool er ikke funnet. **UKJENT**.

### 5.2 Funksjoner for L319-10 (D4)

Klassifisering: **Les** = lesing/sletting av feilkoder og data. **Rutine** = servicerutine eller aktuatorstyring. **Konfig-skriv** = skriver konfigurasjon eller kalibrering. **Flash** = ny programvare i ECU.

| Funksjon | ECU | Klasse | Kilde |
| --- | --- | --- | --- |
| Feilkoder les/slett, alle systemer | Alle | Les | GAP-side + manual V21 |
| Live data (maks 8 verdier) | Alle med LV i GAP-tabellen (PCM, ABS, BCM, RLM, TCM, IPC m.fl.) | Les | GAP-side |
| ECU-info (hardware, strategy, calibration, serienummer) | Alle | Les | Manual V21 |
| Høydejustering foran/bak/alle (offset fra standard), 3 profiler | RLM (luftfjæring) | Konfig-skriv | Manual V21 |
| Kalibrering av høydesensor per hjørne | RLM | Konfig-skriv | Manual V21 |
| EAS-service: test ventiler, re-enable EAS, tøm hjørner/tank/alle, stram/normal toleranse (±3 / ±10 mm), build mode | RLM | Rutine | Manual V21 |
| EPB: kalibrering av lengdeakselerometer, "Unjam", normal/service-posisjon | PBM | Rutine | Manual V21 |
| Kalibrering av giringssensor (yaw rate) | ABS | Rutine/kalibrering | Manual V21 |
| Nullstill adaptive verdier, motor (kun bensin) | PCM | Rutine | Manual V21 |
| Nullstill adaptive verdier, 6-trinns girkasse | TCM | Rutine | Manual V21 |
| Tilleggsvarmer: drivstoffpriming og funksjonstest | AHCM/FFBH | Rutine | Manual V21 |
| Service-intervall reset (advarsel om DPF-oljetellere) | IPC | Rutine | Manual V21 |
| Legg til nøkkel (VIN-låst), tell nøkler | BCM/KVM | Rutine (sikkerhetsrelatert) | Manual V21 |
| Batteribytte (nullstill batteriovervåking) | BCM | Rutine | Manual V21 |
| Valet mode | BCM | Rutine | Manual V21 |
| HVAC: lær aktuatorgrenser, initialiser trinnmotorer | HVAC | Rutine | Manual V21 |
| Vehicle Reset (soft reset alle ECU-er) | Alle | Rutine | Manual V21 |
| CCF-redigering ("tested settings"; full CCF for Pro på forespørsel) | CCF-eier + alle med kopi | Konfig-skriv | Manual V21 |
| Konfig i GAP-tabellen: BCM (DRL, 3-blink, batteritype, TPMS, hengerfeste m.m.), IPC (dekkstørrelse, enheter m.m.), PBM (drive-away release), RCM (belte-påminner), TCM 6-trinn (paddle shift) | BCM, IPC, PBM, RCM, TCM | Konfig-skriv | GAP-side |
| ECU-flash: IPC; TCM med modifisert firmware for paddle shift (6-trinn, Pro) | IPC, TCM | Flash | Manual V21 |
| Injektorbytte (manuell innlegging av injektorkoder) | PCM | Konfig-skriv | Senere manual, HYPOTESE for TDV6: https://www.manualslib.com/manual/3358598/Gap-Diagnostic-Iidtool-Pro-G3.html , https://www.scribd.com/document/798128536/IIDToolV4-00 |

GAP-tabellen er lik for valgene 2010, 2012, 2014 og 2016 under "L319 – Discovery 4 / LR4". Den er en plattformunion og inneholder også TDV8, bensin og 2.7-diesel. GAP skriver selv at tabellen er under arbeid og kan mangle eller ha feil.

---

## 6. JLR SDD vs Pathfinder

- JLR TOPIx "General Diagnostic FAQ's" (G4142441): TOPIx Cloud dekker 17MY for Discovery, Range Rover og Range Rover Sport, og 18MY og nyere for alle biler unntatt XJ. "Use SDD for all other vehicles." Pathfinder oppdateres ikke lenger og er ikke lenger godkjent av JLR. **DOKUMENTERT**. https://topix.jlrext.com/topix/service/procedure/1700886/ODYSSEY_GENERIC/G4142441/en_US
- Følge: En 2016 Discovery 4 (L319) diagnostiseres med **SDD** (Symptom Driven Diagnostics). **SANNSYNLIG** (slutning fra JLR-regelen; L319 er ikke nevnt direkte).
- Samme FAQ: aktivt programmeringsabonnement fra TOPIx kreves for programvaren. Tilgang til "security related diagnostics" krever akkreditert bruker. VCI kobles til PC med USB. **DOKUMENTERT** (gjelder JLR-diagnose generelt; hvilke punkter som gjelder SDD spesifikt er ikke tydelig).
- SDD-utgivelse DVD139-04 (9/2014): programmering av TCM for 10–11MY D4 bensin, og berøringsskjermen kalles "FCDIM – Front Control Display Interface Module" i SDD for 12MY D4. Viser at SDD var forhandlerverktøyet for D4 og gjør ECU-programmering. **DOKUMENTERT**. https://static.nhtsa.gov/odi/tsbs/2014/MC-10213987-9999.pdf
- Bulletin SGI14-44 viser at SDD-prosedyren "Configure GateWay module" ble brukt på 2014MY LR4. **DOKUMENTERT**. https://static.nhtsa.gov/odi/tsbs/2014/SB-10064812-6903.pdf
- Pris, lisensmodell for privatpersoner og eksakt VCI-type for SDD på L319: **UKJENT** (ikke undersøkt i primærkilder).

---

## 7. CCF (Car Configuration File)

Dokumentasjonsnivå. Ingen skriveinstruksjoner.

- Definisjon (GAP-manual V21): CCF inneholder konfigurasjon som alle ECU-er på CAN-nettene trenger. Én ECU (avhengig av bil) sender innholdet av CCF jevnlig på CAN-nettene. Andre ECU-er har en backup av CCF i minnet, som bilen kan bruke hvis én kopi blir korrupt. Alle biler unntatt L322-02-04 bruker denne metoden. **DOKUMENTERT** (GAP). https://www.fullfatrr.com/gallery/albums/userpics/10672/IIDToolV3.00.pdf
- Opphav: CCF ble innført under Ford-eierskapet og inneholder konfigurasjon for både Ford- og Land Rover-biler. Ca. 20 % av innholdet brukes av Land Rover. **DOKUMENTERT** (GAP).
- Kategorier i GAP: "tested settings" (alle IIDTools) og "untested settings" (hele CCF, bare Pro på forespørsel). **DOKUMENTERT** (GAP).
- Hvilken ECU som eier og kringkaster CCF på D4: GAP lister live-verdiene "HSCAN CCF Msg Frequency" og "MSCAN CCF Msg Frequency" under BCM for L319. Det tyder på at BCM kringkaster CCF på begge bussene. **HYPOTESE** (slutning). https://www.gap-diagnostic.com/products/iidtool/
- Eksempel på kobling CCF–programvare: på L319-04 (D3) aktiveres 3-blink i CCF, men på 2005–2006-biler må BCM-programvaren også oppdateres. Viser at CCF-endring ikke alltid er nok. **DOKUMENTERT** (GAP, gjelder D3).
- Backup/restore: IIDTool tar automatisk backup av CCF ved første tilkobling og har "Restore Settings → Car CCF". **DOKUMENTERT** (GAP).
- Risiko som GAP beskriver ved CCF-skriving: verktøyet slår av motoren på L319-10, krever over 11,5 V, tenning av i minst 1 minutt etterpå, feilkoder slettes, navigasjonsskjerm slås av, radiominne kan slettes, one-touch-vindu må læres på nytt. Feil endring kan gjøre bilen ubrukelig ("brick"). **DOKUMENTERT** (GAP).
- JLR-siden: JLR-bulletiner for andre/nyere modeller bruker SDD til å oppdatere CCF fra "As-Built"-data. Ingen L319-spesifikk JLR-kilde for CCF er lest. **UKJENT** for D4.
- Binærformat og lagringsadresser: **UKJENT** (ikke offentlig dokumentert, og ikke søkt videre).

---

## 8. Sikkerhet (SecurityAccess)

Bare eksistens og tool-gating. Ingen algoritmer eller omgåelser er søkt etter eller beskrevet.

- JLR: Tilgang til "security related diagnostics" krever akkreditert bruker. **DOKUMENTERT** (TOPIx FAQ, gjelder JLR-diagnose generelt). https://topix.jlrext.com/topix/service/procedure/1700886/ODYSSEY_GENERIC/G4142441/en_US
- GAP: Nøkkelprogrammering er VIN-låst og krever Advanced-lisens. Kalibrering, CCF-redigering og flash ligger også i Advanced. Funksjonene er altså tool-gated. **DOKUMENTERT** (GAP).
- UDS SecurityAccess (tjeneste 0x27) finnes i ISO 14229. At D4-moduler krever den for skriving, rutiner og flash, er **SANNSYNLIG** (slutning fra tool-gating), men ingen modulspesifikk kilde er funnet.
- OBDb-kilden (2016 LR4) fant DID-er som krever extended session (0x10 03). Det er session-gating, ikke SecurityAccess. **HYPOTESE** for TDV6.
- JLR innførte "Secure Diagnostics" fra 26MY Defender/Discovery. Gjelder ikke 2016 D4. **DOKUMENTERT**. https://topix.jlrext.com/topix/service/procedure/1700886/ODYSSEY_GENERIC/G4142441/en_US

---

## 9. iOS-kompatible OBD-adaptere

| Adapter | Radio | iOS | Protokoller / funksjoner | MS CAN (pinne 3/11) | Verifikasjon |
| --- | --- | --- | --- | --- | --- |
| OBDLink CX | Bluetooth 5.1 BLE | Ja | ISO 15765, SAE J1939, **ISO 11898 (raw CAN)**, ISO 9141, ISO 14230 | Ikke nevnt | DOKUMENTERT (produsent): https://www.obdlink.com/products/obdlink-cx/ |
| OBDLink MX+ | Bluetooth v3.0 Classic (Class 2) | Ja (MFi ikke nevnt på siden; Classic på iOS krever normalt MFi) | Alle lovpålagte OBD-II-protokoller, "Supported by dozens of 3rd party apps" | **Ja**, "MS-CAN and SW-CAN" (Ford/GM) | DOKUMENTERT (produsent): https://www.obdlink.com/products/obdlink-mxp/ . MFi: HYPOTESE |
| Vgate iCar Pro BLE | BLE 4.0 | Ja | ELM327-kompatibel. Oppgitt firmware varierer mellom selgere (v1.4b, v2.2, v2.3). Protokolliste uklar. | UKJENT (trolig nei) | HYPOTESE: https://manuals.plus/asin/B0C244484X , https://obdexpress.co.uk/wholesale/vgate-icar-pro-bluetooth-scanner.html |
| Veepeak OBDCheck BLE+ | Dual mode 4.0 (Classic + LE); iOS via BLE | Ja | ELM327-kompatibel, v2.2-kommandosett (tredjepart) | UKJENT (trolig nei) | Radio/iOS: SANNSYNLIG (produsentmanual via søk): https://cdn.shopify.com/s/files/1/0596/9123/7423/files/OBDCheck_BLE_Plus_User_Instructions-English.pdf . Firmware: HYPOTESE: https://obdadvisor.com/veepeak-ble-vs-ble-plus/ |

Funn som påvirker designet:
- **MS CAN på D4 ligger på pinne 3/11.** Fords MS-CAN ligger også på pinne 3/11 (FORScan-forum: https://forum.forscan.org/viewtopic.php?p=4). Adaptere med Ford MS-CAN-støtte kan derfor fysisk nå D4 MS CAN. At det fungerer på D4 med 125 kbit/s, er **HYPOTESE** og må testes.
- STN2120-brikken (OBD Solutions, brukt i OBDLink-familien) støtter Ford MS CAN og GM SW CAN. Brikken er utgått. **DOKUMENTERT**: https://obdsol.com/solutions/chips/stn2120 . Hvilken brikke som sitter i CX og MX+, står ikke på produktsidene. **UKJENT**.
- Vanlige ELM327-kloner kobler CAN bare til pinne 6/14. Tilgang til MS CAN krever ombygging med bryter. **SANNSYNLIG** (FORScan-forum og Mazda-dokument via søk).
- ELM327-kommandosettet har ATMA (Monitor All), ATSH (Set Header), ATCRA (CAN Receive Address-filter) og ATSP (Set Protocol). Protokoll 6 = ISO 15765-4 CAN (11-bit, 500 kbaud). Protokoll B = USER1 CAN (11-bit, 125 kbaud som standard, justerbar). **DOKUMENTERT** (ELM327-datablad): https://www.elmelectronics.com/wp-content/uploads/2017/01/ELM327DS.pdf . Merk: protokoll B gir riktig bitrate for MS CAN, men hjelper ikke hvis adapteren ikke er koblet til pinne 3/11.
- Ingen av de fire adapterne har dokumentert **både** BLE og MS CAN. For en egen iOS-app (Core Bluetooth/BLE) er OBDLink CX det beste HS CAN-valget. MS CAN fra iOS krever trolig MX+ (Bluetooth Classic, MFi/External Accessory) eller annen maskinvare. **HYPOTESE** (slutning).
- Gjennomstrømning: OBDb-prosjektet målte ca. 13 request/response per sekund totalt gjennom adapteren og ca. 4 UDS-request per sekund for sine egne signaler. Adaptertype ikke oppgitt. **HYPOTESE** som referanseverdi.

---

## Kildeliste

Primærkilder og offisielle kilder:
1. JLR elektrisk bibliotek, Discovery 4 – LR4 MY2011, VIN 551545 > (LHD/RHD, alle motorer): https://www.disco3.co.uk/gallery/albums/userpics/51608/L319_Discovery_4_MY2011_Electric_Diagram_EN_All_Engines_VIN_551545_-.pdf
2. JLR workshop manual LR3 (D3), 418-00 Module Communications Network: https://workshop-manuals.com/landrover/lr3/418-00_module_communications_network/description_and_operation/page_2627/
3. JLR D3 RHD communications network (skjema): https://disco3.co.uk/gallery/albums/userpics/10686/communications_network~0.pdf
4. JLR D3 MY09 LHD 418-00 Module Communications Network: https://www.disco3.co.uk/gallery/albums/userpics/59582/418-00_-_MODULE_COMMUNICATIONS_NETWORK.pdf
5. JLR workshop manual Range Rover (LM), body control systems diagrams: https://workshop-manuals.com/landrover/range_rover_(lm)/v8-4.4l/body_and_frame/body_control_systems/system_information/diagrams/page_6798/
6. JLR Service Action Q406 / SGI14-44, GateWay Module Software Update (2014): https://static.nhtsa.gov/odi/tsbs/2014/SB-10064812-6903.pdf
7. JLR SDD release note DVD139-04, Calibration File V.187 (2014): https://static.nhtsa.gov/odi/tsbs/2014/MC-10213987-9999.pdf
8. JLR TOPIx, General Diagnostic FAQ's (G4142441): https://topix.jlrext.com/topix/service/procedure/1700886/ODYSSEY_GENERIC/G4142441/en_US
9. GAP Diagnostic, IIDTool produktside med funksjonstabell: https://www.gap-diagnostic.com/products/iidtool/
10. GAP Diagnostic, IIDTool BT (G3/G4): https://www.gap-diagnostic.com/shop/iidtool-bt/
11. GAP Diagnostic, 2016 adapter for IIDTool G4: https://www.gap-diagnostic.com/shop/2016-adapter-for-iidtool-g4/
12. GAP IIDTool brukermanual V21, firmware V3.0 (2015): https://www.fullfatrr.com/gallery/albums/userpics/10672/IIDToolV3.00.pdf (speil: https://media.disco3.co.uk/gallery/albums/userpics/11480/IIDToolV3_00-Beta.pdf)
13. ELM327 datablad (Elm Electronics): https://www.elmelectronics.com/wp-content/uploads/2017/01/ELM327DS.pdf
14. OBDLink CX produktside: https://www.obdlink.com/products/obdlink-cx/
15. OBDLink MX+ produktside: https://www.obdlink.com/products/obdlink-mxp/
16. OBD Solutions STN2120: https://obdsol.com/solutions/chips/stn2120
17. Veepeak OBDCheck BLE+ brukermanual: https://cdn.shopify.com/s/files/1/0596/9123/7423/files/OBDCheck_BLE_Plus_User_Instructions-English.pdf

Sekundærkilder, open source og forum:
18. OBDb signalsett 2016 LR4 (fork med modulskanning): https://github.com/mwvolo/Land-Rover-LR4 ; upstream: https://github.com/OBDb/Land-Rover-LR4
19. disco3.co.uk, "How to build yourself a fault code reader and eraser" (FL2-ID-er, D3-adresser): https://www.disco3.co.uk/forum/topic102801.html
20. disco3.co.uk, koblingsskjema MY2012–2016 / GEN2.1: https://disco3.co.uk/forum/topic175320.html
21. disco3.co.uk, feilkodeliste 2014 D4 med GWM: https://www.disco3.co.uk/forum/topic191301-15.html
22. Wikipedia, OBD-II PIDs: https://en.wikipedia.org/wiki/OBD-II_PIDs
23. FORScan-forum, MS CAN på pinne 3 og 11: https://forum.forscan.org/viewtopic.php?p=4
24. Senere IIDTool-manualer: https://www.manualslib.com/manual/3358598/Gap-Diagnostic-Iidtool-Pro-G3.html , https://www.scribd.com/document/798128536/IIDToolV4-00
25. Forum om DPF-regenerering med IIDTool: https://www.fullfatrr.com/forum/post607383.html , https://www.disco3.co.uk/forum/topic180451.html
26. Vgate iCar Pro BLE (manual og forhandler): https://manuals.plus/asin/B0C244484X , https://obdexpress.co.uk/wholesale/vgate-icar-pro-bluetooth-scanner.html
27. Veepeak BLE vs BLE+ (tredjepart): https://obdadvisor.com/veepeak-ble-vs-ble-plus/

---

## Åpne spørsmål / neste eksperimenter

Alle eksperimenter er read-only. Bruk bare lesetjenester (OBD Mode 01/03/09, UDS 0x22, 0x19, 0x3E). Ikke send 0x2E, 0x2F, 0x31, 0x27, 0x34–0x37, 0x11 eller 0x14 uten en egen, bevisst beslutning. Bruk batterilader eller stabil spenning ved lange økter.

Åpne spørsmål:
1. Har MY2016 TDV6 samme buss- og pinnetilordning som MY2011-skjemaet? Skaff MY2014–2016 elektrisk bibliotek (L319) og sammenlign seksjon 418-00.
2. Finnes GWM på prosjektbilen? Hvor sitter den, og filtrerer den trafikk mellom OBD-kontakten og HS/MS CAN?
3. Hvilken ECU eier og kringkaster CCF på D4 (BCM er hypotesen)?
4. Hvilke Mode 01 PID-er støtter 306DT-ECM-en, inkludert DPF-PID 7A/7B/7C/8B?
5. Hvilke CAN-ID-er bruker MS CAN-modulene på D4 for diagnose?
6. Hvilken funksjon har pinne 1, 8 og 9 på diagnosekontakten?
7. Fungerer OBDLink MX+ i Ford MS-CAN-modus mot D4 MS CAN (125 kbit/s)?
8. Har prosjektbilen ZF 8-trinns girkasse (GAP-tabellen viser både 6- og 8-trinns for plattformen)?

Neste eksperimenter:
1. **Motstandsmåling.** Batteri frakoblet. Mål mellom pinne 6 og 14, og mellom pinne 3 og 11. Forventet ca. 60 Ω (to 120 Ω-terminatorer). Bekrefter at begge bussene ligger på kontakten.
2. **Passiv lytting HS CAN.** OBDLink CX, raw CAN eller ATMA, 500 kbit/s, tenning på, motor av. Logg alle ID-er og frekvenser. Hvis kontakten er stille uten forespørsler, tyder det på en gateway som filtrerer.
3. **EOBD-grunnlinje.** Send 01 00, 01 20, 01 40, 01 60, 01 80, 01 A0 til 0x7DF. Dekod støttebitmasker. Les 09 02 (VIN) og 03 (feilkoder).
4. **UDS-identifikasjon på HS.** For hvert ID-par i tabell 3.1: send 0x3E 00 (TesterPresent) og 0x22 F1 8C / F1 91 / F1 90. Sammenlign delenumre med GAP ECU-info eller IIDTool-listen fra samme bil.
5. **Begrenset ID-skanning på HS.** Fysisk request 0x700–0x7F7 med 0x3E 00. Lavt tempo. Registrer alle svar med request + 8.
6. **MS CAN.** Gjenta trinn 2 og 4 på pinne 3/11 med OBDLink MX+ i MS-CAN-modus, 125 kbit/s. Prøv FL2-kandidatene (0x720, 0x733, 0x736, 0x740, 0x741, 0x744, 0x784, 0x7E3) bare med lesetjenester.
7. **Kryssjekk mot IIDTool.** Hvis IIDTool er tilgjengelig: eksporter ECU-liste, feilkoder og live data (f.eks. "DPF Remaining Volume") samtidig som CAN logges passivt. Bruk dette til å finne hvilke DID-er IIDTool leser, uten å skrive noe.
