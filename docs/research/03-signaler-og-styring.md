# 03 – Signaler og styring: karosseri og chassis

Dato: 2026-12-10.
Bil: Land Rover Discovery 4 (L319), 2016, 3.0 TDV6 (306DT), EU/Norge, venstreratt.
Formål: Samle det som er offentlig kjent om kringkastede CAN-signaler for karosseri og chassis. Eieren skal senere bekrefte eller avkrefte dem med **passiv logging** på egen bil.

Denne rapporten gir ingen tillatelse til å sende noe på bilens busser. Alle sendinger følger `docs/sikkerhetspolicy.md`. CCF er bare dokumentasjon.

## Nivåer

| Nivå | Betydning i denne rapporten |
|---|---|
| DOKUMENTERT | Står i en primærkilde for den plattformen som er nevnt (JLR-håndbok, verkstedhåndbok, koblingsskjema, TSB). |
| SANNSYNLIG | To uavhengige kilder er enige, eller én sterk kilde for en nær søskenplattform. |
| HYPOTESE | Én kilde (forum, ett repo, én forfatter) eller vår egen slutning. |
| UKJENT | Ingenting funnet. |

Nivået gjelder påstanden for plattformen i kolonnen «plattform». **For D4 2016 er alle CAN-ID-er i tabellene HYPOTESE eller UKJENT.** Ingen offentlig kilde viser kringkastede D4-meldinger.

## Notasjon

- Byte telles fra 0. «b2 & 0x10» betyr bitmaske 0x10 i byte 2.
- 29-bit ID-er skrives med 8 heks-siffer (for eksempel 0x12E9E6A0). 11-bit ID-er skrives med 3 siffer.
- SmartGauges-kildene skriver «N.VV» for byte N og verdi/maske VV. Vi har oversatt til notasjonen over.
- «SG» = SmartGauges på drive2.ru. «XF» = Jaguar XF X250 DBC-filer. Se kildelisten.
- HS = HS CAN 500 kbit/s. MS = MS CAN 125 kbit/s (se rapport 01 og [S28]).

---

## 1 Sammendrag

- **Ingen offentlige D4-ID-er.** Vi fant ingen kilde med kringkastede CAN-ID-er for D4 (2010–2016). Alle D4-rader er UKJENT.
- **D3 bruker 29-bit ID-er.** To uavhengige kilder viser 29-bit ID-er på D3 (SG, jcianci12). SANNSYNLIG for D3.
- **D4 bruker trolig 11-bit ID-er.** En forumbruker i Oslo har logget en D3 og en D4 og sier meldingene er ulike. Han kobler D4 til 11-bit-familien (Range Rover 2012). 2016 LR4 bruker 11-bit diagnose-ID-er. HYPOTESE.
- **Beste kandidater for D4 kommer fra 11-bit-søsken.** Range Rover L322 2010 (SG) og Jaguar XF X250 (XF DBC) er enige om flere ID-er: turtall 0x295, dører 0x337, tenning 0x477, gir 0x3F3/0x312 og EPB 0x3B9. SANNSYNLIG for disse søsknene. HYPOTESE for D4.
- **JLR-meldinger har tellere og sjekksum.** 0x3F3, 0x312 og MS 0x088 har rullerende teller, sjekksum eller komplement. En node som sender en kopi av en ekte melding vil trolig bli avvist eller gi feilkoder.
- **EAS-fartsgrenser for D4 er DOKUMENTERT** i verkstedhåndbok og eierhåndbok. Terreng velges under 40 km/t og senkes over 50 km/t. Access heves over 10 km/t. Feilmodus gir maks 50 km/t.
- **FFBH sitter på MS CAN på D4** (koblingsskjema MY2011, DOKUMENTERT). På D3 styres den av en MS CAN-melding fra klimamodulen (DOKUMENTERT for D3). Meldingsinnholdet er UKJENT.
- **Tidsstyrt parkeringsvarme finnes i D4-håndboken** (MY2010, «Timed climate control»). Om bilen har funksjonen avhenger av utstyr og CCF.
- **Global åpning av vinduer finnes i D4-håndboken.** Global lukking styres trolig av CCF. Om den er på i norske biler er UKJENT.
- **Automatisk access-høyde ved parkering er ikke funnet for D4.** Funksjonen finnes på nyere JLR-modeller (Velar 2021).
- **Aftermarket EAS-styringer bruker ikke CAN.** XLifter endrer signalet fra høydegiverne. FFBH-styringer bruker Webasto W-Bus.

---

## 2 Signaler

### 2.1 Fart, turtall og gir

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Fart | D3 2006 4.4 | HS | 0x0BD5FDF0 | b4–b5 (b4·255 + b5). b6 & 0x30 = fart gyldig | /100, enhet ukjent | HYPOTESE (motstrid) | [S1] |
| Fart | L322 2010 | HS | 0x29B | b6–b7. b1 & 0x30 = fart gyldig | ukjent | HYPOTESE (motstrid) | [S2] |
| Fart | XF X250 | HS | 0x20B | Motorola, startbit 55, 16 bit (b6–b7) | 0,01 km/t | HYPOTESE | [S5] |
| Hjulfart, 4 hjul | D3 2007 2.7 | HS | 0x1544F9F0 | b1, b3, b5, b7 | ukjent | HYPOTESE | [S4] |
| Hjulfart foran/bak | XF X250 | HS | 0x24B / 0x294 | 15 bit per hjul, Motorola startbit 54 og 38 | 0,01 km/t | HYPOTESE | [S5] |
| Turtall | D3 2006 4.4 | HS | 0x17BDFFE0 | b2–b3 (b2·255 + b3). b4 & 0x02 = gyldig | rå verdi, tolket som o/min | HYPOTESE | [S1] |
| Turtall | D3 2007 2.7 | HS | 0x108CF1F0 | b5–b6, u16 big-endian. Tomgang 0xC821 | /64 er kandidat, ikke validert | HYPOTESE (motstrid) | [S4] |
| Turtall | L322 2010, XF X250 | HS | 0x295 | b6–b7, 13 bit (maks 0x1FFF) | 1 o/min per bit (XF) | SANNSYNLIG | [S2], [S5] |
| Turtall | FL2 2013 | HS | 0x100 | b4–b5 | ukjent | HYPOTESE | [S3] |
| Gir P/R/N/D | D3 2006 4.4 | HS | 0x0979BAB0 | b0 lav nibble: 0 N, 7 R, 8 P, 9 D. b3: 0x30 sport, 0x08 manuell | – | HYPOTESE | [S1] |
| Gir | D3 2007 2.7 | HS | 0x17ADBF70 | b0 «Shift_State» | ukjent | HYPOTESE | [S4] |
| Gir fra TCM | Range Rover, girvelger BH42-7E453-AJ (modell ikke bekreftet) | HS | 0x3F3 | b6: 00 P, 01 R, 02 N, 04 D, 08 S. b2 teller 00–0E. b3 avhenger av b2. b4 FF/FE/FD/FB/F7. b7 0x80 i P | – | SANNSYNLIG (ID, teller, sjekksum). HYPOTESE (girkoder) | [S6], [S5], [S2] |
| Girvelger-forespørsel | samme | HS | 0x312 | b1: 0x20 låst, 0x10 ulåst. b2: 8F P, 8E R, 8D N, 8C D, 88 S. b7 teller | – | SANNSYNLIG (ID). HYPOTESE (koder) | [S6], [S5] |
| Girvelger-knott | samme | HS | 0x2A0 | b3: 00/01/02/04 | – | HYPOTESE | [S6], [S5] |
| Gir | FL2 2013 | HS | 0x1FF | b6: 0 P, 1 R, 2 N, 3 D | – | HYPOTESE | [S3] |
| Gir | XF X250 | HS | 0x353 | 4 bit, Motorola startbit 27 | ukjent | HYPOTESE | [S5] |
| Fart, turtall, gir | **D4 2016** | HS (antatt) | ukjent | ukjent | ukjent | UKJENT | – |

Merknader:

- **Motstrid D3 fart.** SG kaller 0x0BD5FDF0 fart. jcianci12-DBC kaller samme ID «EAS activity». ID-en finnes ikke i jcianci12s kjørelogg.
- **Motstrid D3 turtall.** SG kaller 0x108CF1F0 HDC/DSC. jcianci12 kaller den motordata med turtall.
- **Motstrid 0x29B.** SG (L322) bruker 0x29B til fart. XF-DBC bruker 0x29B til EBD og parkeringsbrems-lampe, og fart ligger i 0x20B.
- **Formel med 255.** SG skriver b·255 og ikke b·256. Det kan være en skrivefeil hos kilden.
- 0x3F3 har teller i b2 og sjekksum i b3 i to kilder ([S5], [S6]). SG sier at b2 og b3 er tellere ([S2]).
- Om D4 2016 bruker samme girvelger-meldinger er UKJENT.

### 2.2 Elektrisk parkeringsbrems (EPB)

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| EPB-status og varsler | D3 2006 4.4 | HS | 0x17B452B0 | b4 statuskoder 0x01 (aktivert, varsel) til 0x0A. b5: 0x04 rød blinkende, 0x08 rød, 0x10 auto P, 0x20 gul | – | HYPOTESE | [S1] |
| EPB | L322 2010 | HS | 0x3B9 | ikke detaljert | – | SANNSYNLIG (ID) | [S2], [S5] |
| EPB-varsler | XF X250 | HS | 0x3B9 | bit 48 gul feil, bit 49 rød, b7 lav nibble varseltilstand, bit 40–41 lyd | – | HYPOTESE (layout) | [S5] |
| EPB | FL2 2013 | HS | 0x369 | b0: 0x02 løsnet, 0x04 blinker. b6 service/feil | – | HYPOTESE | [S3] |
| EPB | **D4 2016** | HS | ukjent | ukjent | – | UKJENT | – |

Merknad: EPB-modulen (D278) sitter på HS CAN på D4 (DOKUMENTERT, MY2011-skjema, se rapport 01).

### 2.3 Dører og bakluke

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Dører, bakluke, panser | L322 2010, XF X250 | HS | 0x337 | b2: 0x01 FL, 0x02 FR, 0x04 RL, 0x08 RR, 0x10 bakluke, 0x20 panser | bit = 1 betyr «åpen» (SG) eller «lukket» (XF) | SANNSYNLIG (ID og bitplass). Polaritet UKJENT | [S2], [S5] |
| Dører | D3 2006 4.4 | MS | 0x08AC0AB0 | FL: b3 & 0x20 / b4 & 0x40. Bakdør: b4 & 0x80. FR: b5 & 0x01. Bakluke: b5 & 0x04. Panser: b1 & 0x40 | – | HYPOTESE | [S1] |
| Dører | FL2 2013 | MS | 0x0B8 | b7: 0x01 FL, 0x02 FR, 0x04 RL, 0x08 RR, 0x10 bakluke, 0x20 panser | – | HYPOTESE | [S3] |
| Dører | XF X250 | MS | 0x0A8 | bit 40–45 (b5): FL, FR, RL, RR, bagasjerom, panser | – | HYPOTESE | [S5] |
| Dør åpen til EAS | **D4** | HS | ukjent | ukjent | – | DOKUMENTERT at meldingen finnes. ID og layout UKJENT | [S10] |

Merknad: D4-verkstedhåndboken sier at sentral koblingsboks (CJB) sender «dør åpen» til luftfjæringen på HS CAN. Det finnes også en kablet reserve hvis bussen er nede [S10].

### 2.4 Vinduer og vindusbrytere

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Vindusposisjon FL/FR/RL/RR | alle undersøkte | – | ukjent | ukjent | ukjent | UKJENT | – |
| Bryterforespørsel vindu | alle undersøkte | – | ukjent | ukjent | ukjent | UKJENT | – |
| Dørmoduler fører/passasjer | D4 MY2011 | MS | – | D253 og D254 er MS CAN-noder | – | DOKUMENTERT | rapport 01, [S31] |

Merknad: Vi fant ingen offentlig kilde med vindus-ID-er på D3, D4, L320, L322, FL2 eller XF. Hvordan bakdørsvinduene styres (LIN eller kabel) er UKJENT.

### 2.5 Utvendig lys

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Blinklys | L322 2010, FL2 2013 | MS | 0x0E0 | b0: 0x08 venstre, 0x10 høyre, 0x40 tilhenger | – | HYPOTESE (én forfatter) | [S2], [S3] |
| Blinklys | XF X250 | MS | 0x0E0 | DLC 2. Bit 8 venstre, bit 9 høyre (b1) | – | HYPOTESE | [S5] |
| Blinklys | D3 2006 4.4 | MS | 0x08AC0AB0 | b2 & 0x30 venstre | – | HYPOTESE | [S1] |
| Fjernlys | D3 2006 4.4 | MS | 0x08AC0AB0 | b1 & 0x20 | – | HYPOTESE | [S1] |
| Fjernlys | FL2 2013 | MS | 0x498 | b4 & 0x20 fjernlys. b5 & 0x40 tåke foran. b0 & 0x08 tåke bak | – | HYPOTESE | [S3] |
| Lysstatus | L322 2010 | MS | 0x490–0x498 (nøyaktig ID uklar) | b4 & 0x20 tåke/fjern. b4 & 0x80 auto | – | HYPOTESE | [S2] |
| Fjernlys- og sidelyslampe | XF X250 | MS | 0x068 | bit 56 fjernlys, bit 59 sidelys, bit 62 auto-lys | – | HYPOTESE | [S5] |
| Sidelys/parkeringslys | L322 2010 | HS | 0x457 | b2 & 0x20 parkeringslys. b2 & 0x02 tåke bak. b7 & 0x20 tåke foran | – | HYPOTESE | [S2] |
| Sidelys | XF X250 | HS | 0x457 | bit 20 (b2 & 0x10) sidelys. Bit 21–22 auto-lys-modus | – | HYPOTESE | [S5] |
| Nærlys | alle undersøkte | – | ukjent | ukjent | – | UKJENT | – |
| Utvendig lys | **D4 2016** | ukjent | ukjent | ukjent | – | UKJENT | – |

Merknader:

- 0x0E0 brukes til blinklys på tre JLR-plattformer (L322, FL2, XF). Bitplassen er ulik mellom SG og XF. ID-en er derfor en god kandidat for D4, men bitene må logges.
- 0x457 på HS er lysstatus både i SG (L322) og XF. Bitene er ulike.

### 2.6 Innvendig lys

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Innvendig lys-modus | D3 2006 4.4 | MS | 0x08AC0AB0 | b0: 0x01 av, 0x02 auto, 0x03 «follow me home» | – | HYPOTESE | [S1] |
| Innvendig lys auto/av | L322 2010 | MS | 0x490–0x498 | b3 & 0x10 | – | HYPOTESE | [S2] |
| Innvendig lys | **D4 2016** | ukjent | ukjent | ukjent | – | UKJENT | – |

### 2.7 Luftfjæring (EAS)

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Hjørnehøyde RL, RR, FR, FL | D3 2007 2.7 AUS | HS | 0x12E9E6A0 | b1 RL, b3 RR, b5 FR, b7 FL. ca. 175 ms | rå tellinger. Normal ca. 184–214 | SANNSYNLIG (ID er EAS). HYPOTESE (layout) | [S4], [S1] |
| EAS-meldinger til instrument | D3 2006 4.4 | HS | 0x12E9E6A0 | b6: 0x02 feil kun normalhøyde, 0x04 feil maks 30 mph, 0x08 senk farten eller senk bilen, 0x10 tilbakestill høyde, 0x20 feil | – | HYPOTESE | [S1] |
| Mål-høyde og modus | D3 2007 2.7 | HS | 0x17CCE6A0 | DLC 6, ca. 300 ms. b1 mål-høyde. b3 «Mode»: 0x00 hvile, 0x60 setter seg, 0x65 nivellerer | rå | HYPOTESE | [S4] |
| Modus (egen analyse av [S4]-logger) | D3 2007 2.7 | HS | 0x17CCE6A0 | b0: 0x20 access, 0x40 normal, 0x50 terreng. b1: 0x97 / 0xC8 / 0xF6. b5: 0x96 / 0xC8 / 0xFF | rå | HYPOTESE (egen tolkning) | [S4] |
| Hjørnehøyde per modus (egen analyse) | D3 2007 2.7 | HS | 0x12E9E6A0 | b1/b3/b5/b7: access 95/99/90/9D, normal CA/CA/BE/CC, terreng F6/FA/F0/F7. b4: 02/06/08 | rå | HYPOTESE (egen tolkning) | [S4] |
| Kompressor | D3 2007 2.7 | HS | 0x17C10030 | b0: 0x24 av, 0x20 på. Ikke sett i loggene | – | HYPOTESE | [S4] |
| Trykk og ventil | D3 2007 2.7 | HS | 0x04C1F6B0 | b1 trykk, b3 ventilvalg, b4–b5 trykk (sakte) | rå | HYPOTESE | [S4] |
| EAS-status med teller | D3 2007 2.7 | HS | 0x17C404B0 | b0 tilstand, b1 verdi, b2 teller, b6 status | rå | HYPOTESE | [S4] |
| EAS-status | L322 2010 | HS | 0x346 | b0: 0x0B access, 0x0C normal, 0x0D terreng, 0x20 feil, 0x40 kun normalhøyde, 0x60 maks 50 km/t. b5: 1 lav lås, 2 lav, 3 motorvei, 5 høy, 6 hever | – | HYPOTESE | [S2] |
| EAS-bryter | **D4** | ukjent | ukjent | ukjent | – | UKJENT (motstrid, se merknad) | [S10], [S31] |
| EAS-kringkasting | **D4 2016** | HS (antatt) | ukjent | ukjent | – | UKJENT | – |

Diagnoseverdier (forespørsel, ikke kringkasting). Fra 2016 LR4 3.0 bensin (US):

| signal | plattform | buss | ID / DID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Høydemodus | LR4 2016 | HS | 0x7D3, DID 3B3C | bitfelt: 1 normal, 2 terreng, 4 access, 0x0D transport | – | HYPOTESE | [S9] |
| Tilstandsord | LR4 2016 | HS | 0x7D3, DID 3B01 | 0x100 normal, 0x400 terreng, 0x800 access | – | HYPOTESE | [S9] |
| Høyde foran / bak | LR4 2016 | HS | 0x7D3, DID 3B71 / 3B72 | invertert | ukjent | HYPOTESE | [S9] |
| Trykk per hjørne | LR4 2016 | HS | 0x7D3, DID 3B03–3B06 | – | /5 psi | HYPOTESE | [S9] |

Merknader:

- **EAS-bryteren på D4.** Verkstedhåndbok-utdraget [S10] beskriver bryteren som kablet, med egne jordveier for opp og ned. MY2011-koblingsskjemaet viser midtkonsollens bryterpanel S350 på HS CAN [S31]. Teksten i [S10] kan være arvet fra D3. Hvilken løsning 2016-bilen har er UKJENT.
- Verkstedhåndboken sier at EAS tar inn langsgående og sideveis akselerasjon, rattvinkel og hjulfart på HS CAN [S10]. DOKUMENTERT at slike meldinger finnes på D4. ID-ene er UKJENT.
- Diagnose-DID-ene krever forespørsler. De er ikke passiv logging. De må gå gjennom DCX-policyen.

### 2.8 Utetemperatur

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Utetemperatur | D3 2006 4.4 | MS | 0x06840BE0 | b2. b4 & 0x30 = gyldig | ukjent. Kilden oppgir område −40 til 417 °F | HYPOTESE | [S1] |
| Utetemperatur | L322 2010, FL2 2013 | MS | 0x4E1 | b7. Fortegn/område-flagg i b6 | b7 / 4 (formel for minus uklar hos kilden) | HYPOTESE (én forfatter) | [S2], [S3] |
| Utetemperatur (forespørsel) | LR4 2016 | HS | 0x7E0, DID F446 | A | A − 40 °C | HYPOTESE | [S9] |
| Utetemperatur | **D4 2016** | ukjent | ukjent | ukjent | ukjent | UKJENT | – |

### 2.9 Tenning og strømmodus

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Tenning på, startknapp | L322 2010, XF X250 | HS | 0x477 | b6 & 0x10 tenning på. b6 & 0x08 startknapp | – | SANNSYNLIG | [S2], [S5] |
| Tenning, nøkkel | L322 2010 | MS | 0x0B8 | b1 & 0x02 tenning. b1 & 0x04 nøkkel | – | HYPOTESE | [S2] |
| Nøkkel, motor går | FL2 2013 | MS | 0x0B8 | b0: 0x14 nøkkel inne, 0x16–0x18 motor går | – | HYPOTESE | [S3] |
| Strømmodus | XF X250 | MS | 0x088 | b2 lav nibble strømmodus. b1 rullerende teller. b3 komplement av strømmodus. b4 høy nibble avledet teller | – | HYPOTESE | [S5] |
| Tenning | **D4 2016** | ukjent | ukjent | ukjent | – | UKJENT | – |

Merknad: XF-DBC-en markerer bit 52 som «IgnitionIsOn» og bit 51 som «EngineStopButtonPressed» i 0x477. Det er samme bitplass som SG oppgir for L322. To uavhengige kilder er enige.

### 2.10 Drivstoffdrevet tilleggsvarmer (FFBH)

| signal | plattform | buss | CAN-ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| FFBH er MS CAN-node (H115, diesel) | D4 MY2011 | MS | – | – | – | DOKUMENTERT | rapport 01, [S31] |
| Styring: driftsmodus fra klimamodul (ATCM) til FFBH | D3 | MS | ukjent | ukjent | – | DOKUMENTERT at meldingen finnes. Innhold UKJENT | [S15] |
| Status fra FFBH | D3 | MS | ukjent | listen er et bilde i kilden | – | DOKUMENTERT at FFBH sender. Innhold UKJENT | [S15] |
| Sperresignaler til FFBH: kollisjon (RCM), lite drivstoff (IPC) | D3 | MS | ukjent | ukjent | – | DOKUMENTERT at de finnes | [S15] |
| Diagnose-ID FFBH | FL2 | MS | 0x7E3 | – | – | HYPOTESE for D4 | rapport 01 |
| W-Bus-ledning | D4 | W-Bus (én tråd) | – | pinne 2 i FFBH-ens 8-pinners kontakt. D4 har ledningen fra fabrikk | – | HYPOTESE (wiki) | [S16] |
| W-Bus fysisk lag | Webasto generelt | W-Bus | – | seriell, 2400 baud, 8E1, XOR-sjekksum | – | SANNSYNLIG (generisk, ikke målt på D4) | [S17], [S18] |
| FFBH-status | **D4 2016** | MS (antatt) | ukjent | ukjent | – | UKJENT | – |

### 2.11 Standard OBD-alternativer

Disse er forespørsler. De er ikke passive. De er nyttige som fasit når man leter etter kringkastede signaler.

| signal | plattform | buss | ID | bytes/bits | skalering | nivå | kilde |
|---|---|---|---|---|---|---|---|
| Turtall, modus 01 PID 0x0C | alle EOBD-biler | HS | 0x7DF / 0x7E0 | A, B | (256·A + B) / 4 o/min | standard (SAE J1979). Støtte på D4: SANNSYNLIG | rapport 01, [S9] |
| Fart, modus 01 PID 0x0D | alle EOBD-biler | HS | 0x7DF / 0x7E0 | A | A km/t | standard. Støtte på D4: SANNSYNLIG | rapport 01, [S9] |
| Utetemperatur, modus 01 PID 0x46 | alle EOBD-biler | HS | 0x7DF / 0x7E0 | A | A − 40 °C | standard. Støtte på D4: UKJENT | [S9] |
| Gir, DID D928 | LR4 2016 | HS | 0x732 | 0 P, 1 R, 2 N, 3 D, 7 sport | – | HYPOTESE | [S9] |

---

## 3 Fabrikkfunksjoner

### 3.1 Automatisk access-høyde

- **Manuelt valg etter tenning av.** Access kan velges i inntil 40 s etter tenning av, hvis førerdøren ikke er åpnet. DOKUMENTERT for D4 [S10].
- **Fjernbetjent heving og senking.** Smartnøkkelen kan heve eller senke bilen når den står stille og tenningen er av. DOKUMENTERT for D4 [S10]. Håndboken har eget avsnitt om dette (s. 178) [S11]. En forumbruker sier at sekvensen krever at varselblinket er på [S26]. HYPOTESE.
- **Automatisk senking ved parkering.** Vi fant ingen slik funksjon for D4 i håndbok, verkstedhåndbok eller CCF-diskusjoner. Et forum mener at IIDTool ikke kan aktivere det. Vi har ikke lest det innlegget direkte. UKJENT for D4. Funksjonen finnes trolig ikke på D4 (HYPOTESE).
- **Søsken L320.** På Range Rover Sport sier en forumbruker at LR-knappen på nøkkelen kan kodes til å heve eller senke [S25]. HYPOTESE. Gjelder ikke nødvendigvis D4.
- **Nyere modeller.** En JLR-bulletin for Range Rover Velar 2021 omtaler valget «auto access height» i komfortmenyen og en CCF-oppdatering [S27]. DOKUMENTERT for Velar. Gjelder ikke D4.

### 3.2 Global åpning og lukking av vinduer med nøkkel

- **D4-håndboken har avsnittet.** Eierhåndboken for D4 MY2010 har avsnittet «Global opening and closing of windows» (s. 18) [S11]. DOKUMENTERT at funksjonen er beskrevet for D4.
- **Betjening (fra søsken L322).** Hold opplåsingsknappen i ca. 3 s for å låse opp og åpne alle vinduer. Et trykk på en knapp eller førerens vindusbryter stopper. Funksjonen kan slås av og på i menyen for kjøretøyinnstillinger [S14]. SANNSYNLIG for D4 (søskenhåndbok).
- **Global lukking.** Forumbrukere sier at global åpning virker på D4 fra MY10. Global lukking krever endring i CCF. Den var ikke tillatt i Australia [S21], [S22]. SANNSYNLIG at global lukking styres av CCF. Om den er på i norske biler er UKJENT.
- **Etter batterifrakobling** må frontvinduene trolig læres opp på nytt med ett-trykks-funksjonen [S21]. HYPOTESE.
- Prosjektregel: Vi beskriver ikke hvordan CCF endres. DCX leser bare.

### 3.3 FFBH som tidsstyrt parkeringsvarmer

- **Tidsstyrt klima (D4, MY2010).** DOKUMENTERT i eierhåndboken [S12]:
  - Varmeren går med motoren av.
  - Mellom +15 og −20 °C varmes kupeen.
  - Under −20 °C går varmen først til motoren.
  - Over 15 °C ventileres kupeen.
  - Hver syklus varer 30 min.
  - To tidsur (Timer 1 og 2) og manuell varme/ventilasjon på berøringsskjermen.
  - Fjernkontroll med rekkevidde ca. 100 m. Opptil 3 fjernkontroller.
  - Sperres ved lite drivstoff eller lavt batteri.
  - Stoppes hvis bilen ikke er kjørt på 24 timer. Slås av når motoren startes.
- **Utstyr og CCF.** Forum sier at tidsstyrt klima og fjernstyring må slås på i CCF. Fjernkontroll har delenummer LR083895 eller LR033464 [S23]. HYPOTESE. Vi leste ikke tråden direkte.
- **Telestart.** D4 har Webasto Thermo Top V EVO. Webasto Telestart T91 skal være fabrikkvalg («Remote Park Heater») på D4. D3-varmeren ignorerer Telestart [S16]. HYPOTESE (wiki).
- **Tilleggsvarme med motoren i gang (D3).** Varmeren går når utetemperaturen er under 5 °C og kjølevæsken er under 75 °C [S15]. DOKUMENTERT for D3. Wikien oppgir under 6 °C [S16].
- **Sperrer (D3).** Kollisjonsmelding fra RCM, lite drivstoff fra IPC og batterispenning utenfor 10,25–15,5 V. Feillås etter 3 mislykkede starter. Effekt 2,5 / 5 kW [S15]. DOKUMENTERT for D3.

### 3.4 EAS-fartsgrenser per modus (D4)

| Modus | Grenser og regler | nivå | kilde |
|---|---|---|---|
| Normal (on-road) | Brukes i ca. 10–160 km/t | DOKUMENTERT | [S13] |
| Terreng (+55 mm) | Velges under 40 km/t. Varsel ved 40–45 km/t. Senkes automatisk til normal over 50 km/t | DOKUMENTERT | [S10], [S13] |
| Access (−50 mm) | Over 20 km/t venter systemet i inntil 1 min. Under 20 km/t senkes den delvis. Full access under 8 km/t. Heves over 10 km/t (til terreng hvis den kom derfra). Kan velges i inntil 40 s etter tenning av hvis førerdøren ikke er åpnet | DOKUMENTERT | [S10] |
| Terreng til access | 105 mm forskjell | DOKUMENTERT | [S13] |
| Crawl (låst access) | Velges under 35 km/t med langt trykk ned. Varsel ved 30–35 km/t. Avbrytes over 40 km/t | DOKUMENTERT | [S10] |
| Utvidet (extended, automatisk) | Avsluttes etter mer enn 3 km/t i 45 s, eller med bryteren. Ekstra løft ved å holde opp i 3 s (senere programvare) | DOKUMENTERT | [S10] |
| Høyfart-senking | Senkes over 160 km/t i mer enn 5 s. Tilbake under 130 km/t i mer enn 30 s. Ikke med tilhenger (senere programvare) | DOKUMENTERT | [S10] |
| Feilmodus | Maks 50 km/t (30 mph). Rødt varsel over 50 km/t | DOKUMENTERT | [S10] |
| Transport | Bare via diagnose | DOKUMENTERT | [S10] |
| Tilhenger | Tilhengerkontakt i bruk sperrer automatiske høydeendringer | DOKUMENTERT | [S13] |

Andre regler fra verkstedhåndboken [S10]. DOKUMENTERT for D4:

- Høydeendring stoppes ved sideveis akselerasjon over 0,2 g. Signalet kommer fra yaw-sensoren i ABS via HS CAN.
- Høydeendring stoppes ved akselerasjon eller oppbremsing over 0,2 g. Beregnet fra fartssignalet på HS CAN.
- Jekk-deteksjon etter 1,2 s.
- Åpen dør stopper endringer. De fortsetter hvis døren lukkes innen 90 s.
- Modulen våkner 2 timer etter tenning av og deretter hver 6. time for å nivellere.
- Mister EAS kontakt med ABS, går bilen til en standardhøyde under normalhøyde.

Merknad: Utdraget [S10] oppgir ikke modellår. Det skiller mellom tidlig og «senere programvare». Hva 2016-bilen har er UKJENT.

---

## 4 Aftermarket-løsninger og hvordan de kobler seg til

### 4.1 Luftfjæring

| Løsning | Tilkobling | Hva den gjør | nivå | kilde |
|---|---|---|---|---|
| XLifter (D3, D4, RRS L320) | Y-kabel på høydegiverne. Ikke CAN | Endrer høydesignalet i sanntid, som elektroniske løftestag. Opptil +125 mm. Ikke fartsbegrenset ifølge forhandler. Trådløs styreboks og app. Har en «recovery»-funksjon ved ABS-feil | DOKUMENTERT (leverandørens beskrivelse) | [S19] |
| Høydegiver (fabrikk) | 3 ledninger: 5 V forsyning, signal, jord | Analog posisjon til EAS-modulen | DOKUMENTERT for D3 | [S20] |
| Signalnivå høydegiver | – | ca. 1,5–2,9 V | HYPOTESE (forum, via søk) | – |
| IIDTool / SDD | OBD-kontakt, diagnose | Endrer høydekalibrering (offset foran/bak/alle, 3 profiler) | DOKUMENTERT (GAP) | rapport 01 |
| Brukererfaring IIDTool | OBD-kontakt | Brukere lagrer løft på f.eks. 20, 35 og 50 mm og får færre fartsvarsler | HYPOTESE (forum) | [S26] |

Vurdering: Når giver-signalet endres, «tror» EAS at bilen står lavere. Fartsgrensene virker da på feil høyde. Høyere bil i høy fart gir dårligere stabilitet. HYPOTESE (egen vurdering). DCX skal aldri gjøre høydeendringer.

### 4.2 FFBH

| Løsning | Tilkobling | nivå | kilde |
|---|---|---|---|
| Webasto 1533-tidsur, med eller uten GSM/fjernkontroll | W-Bus, pinne 2 i 8-pinners kontakt | SANNSYNLIG | [S16] |
| Webasto Telestart T91 | W-Bus. Virker på D4, ikke på D3 | HYPOTESE | [S16] |
| Webasto ThermoCall TC3 / TC4 (GSM) | W-Bus. Virker på D3 og D4 | HYPOTESE | [S16] |
| Danhag, Bell Auto Services, egenbygget (alex_pescaru) | W-Bus | HYPOTESE | [S16] |
| Webasto Thermo Test (diagnose) | K-line-adapter (KKL) til W-Bus. Noen legger W-Bus til OBD-pinne 7 | HYPOTESE | [S16] |
| Arduino/ESP-prosjekter | W-Bus via nivåomformer, 2400 baud 8E1 | SANNSYNLIG (generisk) | [S17], [S18] |

Merknader:

- W-Bus er en egen énledningsbuss. Den er ikke CAN.
- Wikien sier at Thermo Test v2.16.1 trengs for å starte D4-varmeren [S16]. HYPOTESE.
- Et forum sier at en D4-ettermontering fikk feil når CAN våknet mens varmeren gikk, med feillås etter 3 ganger. HYPOTESE (via søk, ikke lest direkte).
- Kommandoer på W-Bus er skriving. DCX gjør ikke dette mot bilen.

### 4.3 CAN-porter og andre prosjekter

| Prosjekt | Plattform | Tilkobling | Hva det viser | nivå | kilde |
|---|---|---|---|---|---|
| SomersetEV rotary gear change | Range Rover-girvelger i elbilombygging | Egen buss, emulerer 0x3F3 | Girvelgeren virker bare når teller og sjekksum er riktige | HYPOTESE | [S6] |
| ryanbrat l322-esp32-canbus | L322 | ESP32 som mellommann (MITM) på HS 500k | Leser 0x288 (bakaksel) og 0x422 (Terrain Response) | HYPOTESE | [S7] |
| Siftah L322-ESP-CanCan | L322 | OBD-forespørsel 0x7DF/0x7E8 | Turtall via OBD, ikke kringkasting | HYPOTESE | [S8] |
| Dutchviking TFT-instrument | D3 / RRS L320 | CAN-oversetter 29-bit til 11-bit | D3- og D4-meldinger er ulike | HYPOTESE | [S24] |

---

## 5 Risikoer

### 5.1 To noder sender samme ID

- **Kollisjon på bussen.** Arbitreringen skiller bare på ID. Sender to noder samme ID samtidig med ulike data, oppstår bitfeil i datafeltet. Det gir feilrammer. standard (CAN 2.0) [S29].
- **Feiltellere og bus-off.** Hver sendefeil øker senderens feilteller (TEC). Over 127 blir noden «error passive». Over 255 går den «bus-off» og slutter å sende. Det kan ramme den ekte modulen. standard [S29]. Forskning viser at dette kan brukes til å slå ut en ECU med vilje [S30].
- **Følge i bilen.** Når en modul går bus-off, mister andre moduler meldingene. De lagrer kommunikasjonsfeil (U-koder). Hvilke koder D4 lagrer er UKJENT.

### 5.2 Tellere og sjekksummer

- 0x3F3 har teller i b2, sjekksum i b3 og komplement i b4–b5 [S5], [S6]. SANNSYNLIG.
- 0x312 har teller i b7 [S6]. HYPOTESE.
- MS 0x088 (XF) har rullerende teller og komplement av strømmodus [S5]. HYPOTESE.
- D3 0x17C404B0 har teller i b2 [S4]. HYPOTESE.
- Girvelgeren i [S6] virker bare når telleren følger forventet rekkefølge. HYPOTESE.
- To kilder for samme ID gir hopp i teller og verdier. Mottakeren vil trolig forkaste meldingen og sette «ugyldige data»-feil. Reaksjonen på D4 er UKJENT.

### 5.3 Luftfjæring

- EAS bruker fart, akselerasjon, rattvinkel, hjulfart og dørstatus fra HS CAN [S10]. DOKUMENTERT.
- Mister EAS ABS-data, går bilen til standardhøyde under normal [S10]. DOKUMENTERT.
- Feilmodus gir maks 50 km/t [S10]. DOKUMENTERT.
- Forstyrrede eller falske fartsdata kan gi feil høyde i feil fart. HYPOTESE (egen vurdering). Derfor sender DCX aldri fart, akselerasjon eller andre chassissignaler (se `docs/sikkerhetspolicy.md`).

### 5.4 Gir og parkeringsbrems

- Gir- og EPB-meldinger er sikkerhetskritiske. Forstyrrelse kan påvirke parkeringslås eller automatisk brems. HYPOTESE (egen vurdering).

### 5.5 FFBH

- Varmeren låser seg etter 3 mislykkede starter (D3) [S15]. DOKUMENTERT for D3.
- Forum melder om feil og feillås på D4 når CAN våkner under drift. HYPOTESE.
- Gal trafikk på W-Bus eller CAN kan låse varmeren. Opplåsing krever diagnose eller strømbrudd [S16]. HYPOTESE.

### 5.6 Passiv logger

- **ACK er en sending.** En CAN-kontroller i vanlig modus sender ACK-bit og feilrammer. Lytting må skje i lyttemodus (listen-only). standard [S29].
- **Feil bitrate.** En node med feil bitrate (500k på MS, 125k på HS) lager feilrammer og forstyrrer bussen. standard [S29].
- **Vekking og batteri.** Trafikk på bussen kan holde moduler våkne. EAS våkner selv etter 2 timer og hver 6. time [S10]. En logger må tåle dette uten å vekke bussen. HYPOTESE for D4.
- **Mellommann (MITM).** En port som deler bussen gir forsinkelse. Hvis porten svikter, deles bussen i to. Det gir kommunikasjonsfeil i mange moduler. HYPOTESE (egen vurdering).

### 5.7 CCF

- Feil CCF kan slå av funksjoner eller moduler. Prosjektet skriver aldri CCF. Global lukking, tidsstyrt klima og lignende dokumenteres bare.

---

## 6 Åpne spørsmål

1. Bruker D4 2016 11-bit ID-er på både HS og MS? Test: passiv logg, se på IDE-biten.
2. Hvilke ID-er kringkaster D4 for fart, turtall, gir, dører, lys, EAS, tenning og utetemperatur? Kandidater å se etter: 0x20B, 0x295, 0x29B, 0x3F3, 0x312, 0x337, 0x3B9, 0x457, 0x477 på HS. 0x0E0, 0x0B8, 0x4E1 på MS. 0x346 for EAS.
3. D3-motstrid: Er 0x0BD5FDF0 fart eller EAS-aktivitet? Er 0x108CF1F0 turtall eller HDC?
4. L322 mot XF: Er 0x29B fart eller EBD/parkeringsbrems?
5. Dørbitene i 0x337: betyr 1 «åpen» eller «lukket»?
6. EAS-bryteren på 2016-bilen: kablet eller via S350 på HS CAN?
7. FFBH på D4: Hvilken modul sender styremeldingen på MS CAN, og hva står i den? Hvilke statusmeldinger sender varmeren?
8. Finnes W-Bus-ledningen i pinne 2 på denne bilen?
9. Er global lukking på i norske D4? Hva heter CCF-parameterne? (Bare lesing.)
10. Har bilen tidsstyrt klima eller Telestart? Sjekk menyen og les CCF.
11. Gjelder «senere programvare»-reglene (høyfart-senking, ekstra løft) for 2016?
12. Vindusposisjon og bryterforespørsler: Ingen offentlige data. Går bakvinduene via LIN?
13. Har D4-meldingene for dører, lys og tenning teller eller sjekksum?

---

## 7 Kildeliste

- [S1] SmartGauges, «CAN коды Discovery3 4.4 2006MY», drive2.ru, 2021-01-02. Én forfatters notater. https://www.drive2.ru/b/578407713592049777/
- [S2] SmartGauges, CAN-koder Range Rover (L322) 2010MY, drive2.ru, 2021-05-11. Forfatteren sier at noen tolkninger er usikre. https://www.drive2.ru/b/588586167608284905/
- [S3] SmartGauges, CAN-koder Freelander 2 2013MY, drive2.ru. https://www.drive2.ru/b/578407438714142951/
- [S4] jcianci12/discovery-3. D3 2007 2.7 TDV6, høyreratt, Australia. DBC `can/rediscovery3.dbc`, logger i `captures/`, `docs/D3_CAPTURE_SIGNAL_STATUS.md`. Siste commit 2026-12-09. README-ID-ene finnes ikke i loggene. DBC-ID-ene gjør det. https://github.com/jcianci12/discovery-3
- [S5] fsfarmscaper/jaguar-xf-x250-can. Jaguar XF X250, `hs_bus.dbc` og `ms_bus.dbc`, benk-målinger. https://github.com/fsfarmscaper/jaguar-xf-x250-can
- [S6] SomersetEV/LandRover-rotary-gear-change, «Canbus messages and pinout.txt», 2023. https://github.com/SomersetEV/LandRover-rotary-gear-change
- [S7] ryanbrat/l322-esp32-canbus. https://github.com/ryanbrat/l322-esp32-canbus
- [S8] Siftah/L322-ESP-CanCan. https://github.com/Siftah/L322-ESP-CanCan
- [S9] mwvolo/Land-Rover-LR4 (OBDb). 2016 LR4 3.0 bensin, US. https://github.com/mwvolo/Land-Rover-LR4
- [S10] «D4 Workshop Manual», luftfjæring, utdrag på 19 sider. Modellår ikke oppgitt. Vedlegg på landroverforums.com. https://landroverforums.com/forum/attachments/lr4-38/front-suspension-dropping-overnight-119596/d4workshopmanual-suspension2-57625d1700668713
- [S11] Discovery 4 Owner's Handbook LRL 10 02 53 101 (MY2010), TOPIx 124707, innholdsfortegnelse. https://topix.landrover.jlrext.com/topix/service/procedure/124707/PDF/bd59191e-4fd0-4e68-aa8a-acdbe1137370/en_GB?page=1
- [S12] Samme håndbok, «Timed climate control». https://topix.landrover.jlrext.com/topix/service/procedure/124707/PDF/1002aa83-d247-485d-b888-84cefbb3c49f/en_GB?page=1
- [S13] Samme håndbok, luftfjæring. https://topix.landrover.jlrext.com/topix/service/procedure/124707/PDF/7086ec22-d124-40ad-a2b8-52c962ebefbf/en_GB?page=1
- [S14] Range Rover (L322) eierhåndbok, TOPIx 112868, nøkkel og global åpning. Søskenplattform. https://topix.landrover.jlrext.com/topix/service/procedure/112868/PDF/e04c5f33-804c-46c9-8e35-0bb32102b29f/en_GB?page=1
- [S15] LR3/Discovery 3 Workshop Manual 412-02B Auxiliary Heating. https://workshop-manuals.com/landrover/lr3/412-02b_auxiliary_heating/description_and_operation/ og https://workshop-manuals.com/landrover/lr3/412-02b_auxiliary_heating/description_and_operation/page_2245/
- [S16] DISCO3.CO.UK Knowledge Base, «Fuel Burning Heater». https://www.disco3.co.uk/wiki/Fuel_Burning_Heater
- [S17] H4jen/webasto (W-Bus, Arduino), 2018. https://github.com/H4jen/webasto
- [S18] libwbus. https://sourceforge.net/projects/libwbus/
- [S19] Roverparts, XLifter. https://www.roverparts.com/suspension/lift-control-tools/XLIFTER/
- [S20] D3 suspension diagnostics (opplæringsmateriell). https://www.disco3.co.uk/gallery/albums/userpics/15290/D3_suspension_diagnostics.pdf
- [S21] AULRO, «D4 Global closing function», 2011–2014. https://www.aulro.com/afvb/archive/index.php/t-128801.html
- [S22] AULRO, «Global Windows Close & Open», 2019. https://www.aulro.com/afvb/archive/index.php/t-273288.html
- [S23] DISCO3.CO.UK, tråd om tidsstyrt klima og fjernkontroll. Ikke lest direkte (tidsavbrudd). Innhold fra søkesammendrag. https://disco3.co.uk/forum/timed-climate-remote-123137-15.html
- [S24] RRSPORT.CO.UK, «TST Instrument Cluster Retrofit», 2025 (Dutchviking). https://www.rrsport.co.uk/forum/post649123.html
- [S25] RRSPORT.CO.UK, tråd om access-høyde (L320/L494). https://www.rrsport.co.uk/forum/post582417.html
- [S26] AULRO, «Gap Diagnostic IID Tool Questions», side 7. https://www.aulro.com/afvb/l319-discovery-3-and-4-a/247552-gap-diagnostic-iid-tool-questions-7-print.html
- [S27] JLR Technical Bulletin N534, Range Rover Velar 2021, CCF-oppdatering for «auto access height». https://static.nhtsa.gov/odi/tsbs/2021/MC-10187959-0001.pdf
- [S28] AULRO, D4 MS CAN-logging 2018 (125 kbit/s bekreftet, ID-er i vedlegg som ikke er synlige). https://www.aulro.com/afvb/archive/index.php/t-266356.html
- [S29] Bosch, CAN Specification 2.0. https://edisciplinas.usp.br/pluginfile.php/4302732/mod_resource/content/2/can2spec%20%20-%20Bosch.pdf
- [S30] K.-T. Cho og K. G. Shin, «Error Handling of In-vehicle Networks Makes Them Vulnerable», CCS 2016. https://rtcl.eecs.umich.edu/rtclweb/assets/publications/2016/ktcho_busoff_CCS_16.pdf
- [S31] L319 Discovery 4 MY2011 koblingsskjema (fra VIN 551545). Grunnlag for bussoversikten i rapport 01. https://www.disco3.co.uk/gallery/albums/userpics/51608/L319_Discovery_4_MY2011_Electric_Diagram_EN_All_Engines_VIN_551545_-.pdf

Rapport 01 (`docs/research/01-kjoretoy-diagnostikk.md`) har bussoversikt, OBD-pinner og diagnose-ID-er.
