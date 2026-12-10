#!/usr/bin/env python3
"""Builds data/ecu_matrix.json and data/feature_matrix.json.

Inputs: docs/research/ecu_findings.json (research agent output, Norwegian verification labels)
plus the feature list below, which is transcribed from docs/research/01-kjoretoy-diagnostikk.md §5.2
(GAP IIDTool manual V21 and product page). Nothing here is verified on the user's vehicle:
`verified_on_vehicle` stays false until an EXP-* experiment proves it.

Run: python3 scripts/build_matrices.py && ./scripts/sync_shared.sh
"""
from __future__ import annotations

import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LABEL = {"DOKUMENTERT": "documented", "SANNSYNLIG": "probable", "HYPOTESE": "hypothesis", "UKJENT": "unknown"}
GAP = "https://www.gap-diagnostic.com/products/iidtool/"
GAP_MANUAL = "https://www.fullfatrr.com/gallery/albums/userpics/10672/IIDToolV3.00.pdf"
TOPIX = "https://topix.jlrext.com/topix/service/procedure/1700886/ODYSSEY_GENERIC/G4142441/en_US"


def hex_or_none(value):
    return int(value, 16) if isinstance(value, str) else None


def ecu_matrix() -> dict:
    findings = json.loads((ROOT / "docs/research/ecu_findings.json").read_text())
    modules = []
    for f in findings:
        modules.append({
            "acronym": f.get("acronym"),
            "name": f["name"],
            "purpose": f.get("purpose"),
            "bus": f.get("bus"),
            "bitrate_kbps": f.get("bitrate_kbps"),
            "diag_protocol": f.get("diag_protocol"),
            "request_id": hex_or_none(f.get("request_id")),
            "response_id": hex_or_none(f.get("response_id")),
            "verification": LABEL.get(f.get("verification"), "unknown"),
            # Only an on-vehicle experiment may flip this. DiagnosticPolicy.verifiedModuleIDs reads it.
            "verified_on_vehicle": False,
            "sources": f.get("sources", []),
            "notes": f.get("notes", ""),
        })
    return {
        "vehicle": {
            "model": "Land Rover Discovery 4 (L319)", "model_year": 2016, "engine": "3.0 TDV6 (306DT)",
            "market": "Norge/EU", "steering": "LHD", "drive": "4WD",
        },
        "buses": [
            {"name": "HS CAN", "obd_pins": [6, 14], "bitrate_kbps": 500, "verification": "probable",
             "notes": "Pinne 6/14 dokumentert for MY2011; bitrate dokumentert for D3, sannsynlig for D4."},
            {"name": "MS CAN", "obd_pins": [3, 11], "bitrate_kbps": 125, "verification": "probable",
             "notes": "Pinne 3/11 dokumentert for MY2011. Vanlige ELM327-kloner er ikke koblet hit."},
            {"name": "CCP CAN", "obd_pins": [12, 13], "bitrate_kbps": None, "verification": "documented",
             "notes": "Direkte til ECM (MY2011-skjema). Formål og bitrate ukjent. Ikke i bruk i DCX."},
            {"name": "MOST", "obd_pins": [], "bitrate_kbps": 24000, "verification": "probable",
             "notes": "Optisk infotainmentbuss. Ikke tilgjengelig fra OBD."},
            {"name": "LIN", "obd_pins": [], "bitrate_kbps": 9.6, "verification": "probable",
             "notes": "Lokale underbusser. Ikke tilgjengelig fra OBD."},
        ],
        "modules": modules,
        "generated_from": "docs/research/ecu_findings.json",
    }


SIGNAL_DOC = "docs/research/03-signaler-og-styring.md"


def feature(fid, function, ecu, category, purpose, tools, dcx, level, safe_read, prerequisites, risk, recovery,
            verification="documented", sources=(GAP_MANUAL,), notes=""):
    return {
        "id": fid, "function": function, "ecu": ecu, "category": category, "purpose": purpose,
        "documented_support": tools, "dcx_support": dcx, "policy_level": level, "safe_read": safe_read,
        "prerequisites": prerequisites, "risk": risk, "recovery": recovery, "verification": verification,
        "sources": list(sources), "notes": notes,
    }


def feature_matrix() -> dict:
    gap_sdd = ["GAP IIDTool (Advanced)", "JLR SDD"]
    f = [
        feature("read-obd-dtc", "Les standard OBD-feilkoder (mode 03/07/0A)", "ECM, TCM", "read",
                "Lovpålagte EOBD-feilkoder", ["Alle OBD-verktøy", "IIDTool", "SDD"], "implemented", "L1", True,
                ["Tenning på"], "Ingen kjent risiko (lesing)", "Ikke relevant",
                sources=["https://en.wikipedia.org/wiki/OBD-II_PIDs"]),
        feature("read-obd-live", "Standard live-data (mode 01)", "ECM", "read",
                "Turtall, temperaturer, trykk, last, drivstoff", ["Alle OBD-verktøy"], "implemented", "L1", True,
                ["Tenning på eller motor i gang"], "Ingen kjent risiko (lesing)", "Ikke relevant",
                sources=["https://en.wikipedia.org/wiki/OBD-II_PIDs"]),
        feature("read-vin", "Les VIN og kalibrerings-ID (mode 09)", "ECM", "read", "Identifikasjon",
                ["Alle OBD-verktøy"], "implemented", "L1", True, ["Tenning på"], "Ingen kjent risiko",
                "Ikke relevant", sources=["https://en.wikipedia.org/wiki/OBD-II_PIDs"]),
        feature("read-uds-dtc", "Les produsentfeilkoder alle systemer (UDS 0x19)", "Alle", "read",
                "Feilkoder med status og failure type", ["IIDTool", "SDD"], "implemented", "L2", True,
                ["Tenning på", "Modul-ID verifisert på egen bil"], "Lav (lesing). Ukjente moduler blokkeres.",
                "Ikke relevant", sources=[GAP, GAP_MANUAL],
                notes="Appen sender bare til 0x7E0–0x7E7 og modul-ID-er med verified_on_vehicle=true."),
        feature("read-ecu-info", "ECU-info: hardware, strategy, kalibrering, serienummer (UDS 0x22 F1xx)", "Alle",
                "read", "Versjonsoversikt og sporbarhet", ["IIDTool", "SDD"], "implemented", "L2", True,
                ["Tenning på", "Modul-ID verifisert"], "Lav (lesing)", "Ikke relevant"),
        feature("read-live-mfr", "Produsentspesifikke live-verdier (DPF, EGT, lufttrykk, høyde)", "PCM, RLM, TCM",
                "read", "Diesel- og luftfjæringsdata", ["IIDTool"], "research", "L2", True,
                ["DID og skalering dokumentert eller observert", "Modul-ID verifisert"],
                "Lav, men verdier uten dokumentert skalering vises aldri som sikre",
                "Ikke relevant", verification="probable", sources=[GAP, "https://github.com/mwvolo/Land-Rover-LR4"],
                notes="RLM-DID 0x3B03–0x3B06 (lufttrykk) og 0x3B71/0x3B72 (høyde) er HYPOTESE fra 2016 LR4 bensin."),
        feature("passive-can", "Passiv CAN-logging (listen-only)", "HS CAN / MS CAN", "read",
                "Forskning, signalkartlegging uten å sende", ["CAN-loggere"], "implemented", "L0", True,
                ["DCX-gateway med transceiver i silent/listen-only"], "Ingen sending. Feil kobling kan likevel skade.",
                "Koble fra", sources=["docs/sikkerhetspolicy.md"]),
        feature("clear-dtc", "Slett feilkoder (OBD 0x04 / UDS 0x14)", "Alle", "service",
                "Etter reparasjon", ["Alle OBD-verktøy", "IIDTool", "SDD"], "blocked", "L3", False,
                ["Feil utbedret", "Feilkoder lagret i rapport først"],
                "Sletter freeze frame og readiness. Kan skjule feil før EU-kontroll.",
                "Kjør bilen til readiness er satt igjen",
                notes="Blokkert mot bil i v1. Kan åpnes senere med eksplisitt bekreftelse og logg."),
        feature("eas-height", "Høydejustering luftfjæring (offset, 3 profiler)", "RLM", "config_write",
                "Justere kjørehøyde", gap_sdd, "documentation_only", "L4", False,
                ["Bil på plant underlag", "Stabil spenning", "Backup av kalibrering"],
                "Feil høyde påvirker stabilitet, lys og ABS/DSC", "Gjenopprett lagret kalibrering med IIDTool/SDD"),
        feature("eas-sensor-cal", "Kalibrering av høydesensor per hjørne", "RLM", "config_write",
                "Etter bytte av sensor", gap_sdd, "documentation_only", "L4", False,
                ["Målt hjulsenter-til-skjerm-høyde", "Plant underlag"], "Feil kalibrering gir feil høyde",
                "Ny kalibrering med verktøy"),
        feature("eas-service", "EAS-service: ventiltest, tømme hjørner, re-enable, build mode", "RLM", "routine",
                "Feilsøking og reparasjon av luftfjæring", gap_sdd, "documentation_only", "L3", False,
                ["Bil sikret på løftebukk/støtter før tømming"], "Bilen kan senke seg brått. Klemfare.",
                "Re-enable EAS med verktøy"),
        feature("epb-service", "EPB: servicemodus, unjam, akselerometerkalibrering", "PBM", "routine",
                "Bremseklosser bak", gap_sdd, "documentation_only", "L3", False,
                ["Hjul sikret", "Følg prosedyre"], "Bilen kan rulle. Feil kalibrering påvirker EPB-utløsing.",
                "Avslutt servicemodus med verktøy"),
        feature("yaw-cal", "Kalibrering av giringssensor", "ABS", "routine", "Etter bytte/justering",
                gap_sdd, "documentation_only", "L3", False, ["Plant underlag"], "Påvirker DSC", "Ny kalibrering"),
        feature("tcm-adapt-reset", "Nullstill adaptive verdier 6-trinns girkasse", "TCM", "routine",
                "Etter oljeskift eller reparasjon", gap_sdd, "documentation_only", "L3", False,
                ["Riktig oljenivå og temperatur"], "Hardere skift til ny tilpasning", "Kjør tilpasningssyklus"),
        feature("ffbh-prime", "Tilleggsvarmer: drivstoffpriming og funksjonstest", "FFBH", "routine",
                "Etter tomkjøring eller service", gap_sdd, "documentation_only", "L3", False,
                ["Nok drivstoff", "God ventilasjon"], "Brann/røyk ved feil", "Stopp rutinen"),
        feature("service-reset", "Service-intervall reset", "IPC", "routine", "Etter service", gap_sdd,
                "documentation_only", "L3", False, ["Service utført"],
                "På DPF-biler nullstilles også motorens oljetellere (påvirker regenerering, GAP-advarsel)",
                "Ingen enkel angring"),
        feature("battery-reset", "Batteribytte: nullstill batteriovervåking", "BCM", "routine",
                "Etter batteribytte", gap_sdd, "documentation_only", "L3", False, ["Riktig batteritype"],
                "Feil lading ved feil batteritype", "Gjenta med riktig type"),
        feature("hvac-learn", "HVAC: lær aktuatorgrenser", "HVAC", "routine", "Etter bytte av trinnmotor",
                gap_sdd, "documentation_only", "L3", False, ["Tenning på"], "Lav", "Gjenta rutinen"),
        feature("vehicle-reset", "Vehicle Reset (myk reset av alle ECU-er)", "Alle", "routine",
                "Feilsøking", gap_sdd, "blocked", "L3", False, ["Bil stillestående"],
                "Kan påvirke systemer under drift", "Tenning av/på"),
        feature("key-add", "Legg til nøkkel", "BCM/KVM", "security", "Nøkkelprogrammering",
                ["GAP IIDTool (Advanced, VIN-låst)", "JLR SDD (akkreditert)"], "never", "L4", False,
                ["Akkreditert verktøy"], "Tyverisikring. Utenfor prosjektets mandat.", "Forhandler",
                sources=[GAP_MANUAL, TOPIX],
                notes="Startsperre og tilgangsbeskyttelse skal ikke omgås. Ingen implementasjon planlagt."),
        feature("ccf-edit", "CCF-redigering (konfigurasjon)", "CCF-eier (BCM, HYPOTESE) + alle med kopi",
                "config_write", "Aktivere/deaktivere funksjoner (DRL, TPMS, hengerfeste, enheter)", gap_sdd,
                "documentation_only", "L4", False,
                ["Backup av CCF", ">11,5 V stabil spenning", "Motor av", "Tenning av ≥1 min etterpå"],
                "Feil endring kan gjøre bilen ubrukelig ('brick'). Radiominne og vindusinnlæring kan tapes.",
                "Gjenopprett CCF-backup med IIDTool/SDD",
                notes="DCX leser og dokumenterer bare. Ingen CCF-skriving mot bilen."),
        feature("ecu-flash", "ECU-flash (IPC, TCM)", "IPC, TCM", "flash", "Programvareoppdatering",
                ["GAP IIDTool Pro", "JLR SDD"], "never", "L4", False, ["Lader tilkoblet", "Riktig programvare"],
                "Avbrutt flash kan ødelegge modulen", "Forhandler"),
        feature("injector-codes", "Injektorkoder (manuell innlegging)", "PCM", "config_write", "Etter injektorbytte",
                ["GAP IIDTool (senere versjoner)", "JLR SDD"], "documentation_only", "L4", False,
                ["Korrekte koder fra injektorene"], "Feil koder gir dårlig forbrenning", "Legg inn riktige koder",
                verification="hypothesis",
                sources=["https://www.manualslib.com/manual/3358598/Gap-Diagnostic-Iidtool-Pro-G3.html"]),
        feature("body-status", "Status for dører, vinduer, lys, luftfjæring, parkeringsbrems og gir",
                "BCM/CJB, RLM, EPB, TCM (kringkasting)", "read",
                "Se tilstanden til bilens funksjoner uten å spørre modulene", ["SDD (live data)", "IIDTool (live data)"],
                "research", "L0", True, ["DCX-gateway i listen-only"], "Ingen kjent risiko (passiv lytting)",
                "Ikke relevant", verification="hypothesis", sources=[SIGNAL_DOC],
                notes="Simulatorprofil er implementert. Bilprofilen er tom til hvert signal er funnet med markører "
                      "og bekreftet med et nytt opptak (EXP-003)."),
        feature("comfort-control", "Styring via bilens egne bryter-meldinger (luftfjæringshøyde, vinduer, innvendig lys)",
                "RLM, BCM/CJB, dørmoduler", "control", "Gjøre det samme som bilens egne brytere, fra appen",
                ["Bilens egne brytere", "Nøkkelens globale åpning/lukking"], "research", "V2", False,
                ["Bilen står stille", "Bryter-meldingen er tatt opp fra denne bilen og verifisert",
                 "Din bekreftelse i appen"],
                "Bilen beveger seg eller vinduer lukkes. Bilens egne sperrer (fartsgrenser, klemsikring) beholdes.",
                "Bruk bilens egen bryter", verification="hypothesis", sources=[SIGNAL_DOC],
                notes="Implementert mot simulatoren. Mot bilen sperret til hver melding er tatt opp og verifisert "
                      "(data/control_catalog.json)."),
        feature("eas-auto-access", "Automatisk tilgangshøyde i P med parkeringsbrems", "RLM (via DCX-gateway)",
                "control", "Senke bilen automatisk ved parkering", ["Undersøkes om bilen har dette fra fabrikk"],
                "research", "V2", False, ["Fart 0", "Girvelger i P", "Parkeringsbrems på", "Slått på av deg"],
                "Bilen senker seg uten at du trykker. Ingen skal være under eller inntil bilen.",
                "Slå av automatikken, bruk høydebryteren", verification="hypothesis", sources=[SIGNAL_DOC],
                notes="Utløses én gang hver gang bilen settes i park, aldri når den slås på mens bilen står parkert. På bilen må logikken ligge i gatewayen, fordi iOS ikke "
                      "kjører apper pålitelig i bakgrunnen."),
        feature("ffbh-remote", "Fjernstart av motorvarmer (FFBH)", "FFBH", "control", "Forvarme motor og kupé",
                ["Fabrikktimer (CCF)", "Ettermontert fjernstart"], "research", "V2", False,
                ["Bilen står ute", "Nok drivstoff og batterispenning"], "Brenner diesel: aldri i lukket rom (kullos).",
                "Stopp varmeren", verification="hypothesis", sources=[SIGNAL_DOC],
                notes="Metoden er ikke avklart (fabrikktimer, ettermontert modul eller W-Bus)."),
        feature("eas-hold-at-speed", "Holde bilen hevet eller senket over bilens fartsgrenser", "RLM", "control",
                "Overstyre bilens automatiske høydeendring", [], "never", "L4", False, [],
                "Endret tyngdepunkt og fjæring i fart øker faren for velt og ustabil bil.", "Ikke relevant",
                verification="hypothesis", sources=[SIGNAL_DOC]),
        feature("dpf-regen", "Tvungen DPF-regenerering", "PCM", "routine", "Sotfilter",
                ["JLR SDD", "GAP (uklart for L319)"], "documentation_only", "L3", False,
                ["Motor varm", "Fritt rom", "Nok drivstoff"], "Svært høy eksostemperatur. Brannfare.",
                "Avbryt rutinen", verification="hypothesis",
                sources=["https://www.fullfatrr.com/forum/post607383.html"]),
    ]
    return {"generated_from": "docs/research/01-kjoretoy-diagnostikk.md §5.2", "features": f,
            "legend": {
                "dcx_support": {
                    "implemented": "Implementert og testet i simulator",
                    "research": "Under forskning i lab; kun lesing",
                    "documentation_only": "Kun dokumentert. Ingen kode som sender dette til bilen.",
                    "blocked": "Blokkert av sikkerhetspolicyen mot bil i v1",
                    "never": "Utenfor mandat. Skal ikke implementeres.",
                },
                "policy_level": {"L0": "passiv", "L1": "standard lesing", "L2": "produsentlesing",
                                 "V2": "styring etter policy v2 (bare verifiserte bryter-meldinger)",
                                 "L3": "service (blokkert mot bil)", "L4": "skriving/flash/sikkerhet (aldri)"},
            }}


def main() -> None:
    (ROOT / "data/ecu_matrix.json").write_text(json.dumps(ecu_matrix(), ensure_ascii=False, indent=1) + "\n")
    (ROOT / "data/feature_matrix.json").write_text(json.dumps(feature_matrix(), ensure_ascii=False, indent=1) + "\n")
    print("skrev data/ecu_matrix.json og data/feature_matrix.json")


if __name__ == "__main__":
    main()
