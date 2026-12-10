#include "dcx_control.h"

#include <stdio.h>
#include <string.h>

#define SPEED_ZERO_KMH 0.5

static const char *const VERIFICATION_NAMES[] = {"unknown",  "hypothesis", "probable", "verified",
                                                 "documented", "standard", "simulated"};

const char *dcx_verification_name(uint8_t verification)
{
    return verification < sizeof VERIFICATION_NAMES / sizeof VERIFICATION_NAMES[0] ? VERIFICATION_NAMES[verification]
                                                                                    : "unknown";
}

uint8_t dcx_verification_from_name(const char *name)
{
    for (uint8_t i = 0; i < sizeof VERIFICATION_NAMES / sizeof VERIFICATION_NAMES[0]; i++) {
        if (name && strcmp(name, VERIFICATION_NAMES[i]) == 0) return i;
    }
    return DCX_VER_UNKNOWN;
}

const char *dcx_target_name(dcx_target_t target)
{
    switch (target) {
    case DCX_TARGET_VEHICLE:
        return "vehicle";
    case DCX_TARGET_BENCH:
        return "bench";
    case DCX_TARGET_SIMULATOR:
        return "simulator";
    }
    return "vehicle";
}

/* Vehicle: verified only. Bench: verified or probable. Simulator: simulated, verified or probable. */
bool dcx_signal_trusted(dcx_target_t target, uint8_t v)
{
    switch (target) {
    case DCX_TARGET_VEHICLE:
        return v == DCX_VER_VERIFIED;
    case DCX_TARGET_BENCH:
        return v == DCX_VER_VERIFIED || v == DCX_VER_PROBABLE;
    case DCX_TARGET_SIMULATOR:
        return v == DCX_VER_SIMULATED || v == DCX_VER_VERIFIED || v == DCX_VER_PROBABLE;
    }
    return false;
}

const dcx_control_def_t *dcx_control_find(const char *id, size_t *index)
{
    for (size_t i = 0; id && i < DCX_CONTROL_COUNT; i++) {
        if (strcmp(DCX_CONTROLS[i].id, id) == 0) {
            if (index) *index = i;
            return &DCX_CONTROLS[i];
        }
    }
    return NULL;
}

static bool refused(const char *id)
{
    for (size_t i = 0; i < DCX_REFUSED_COUNT; i++) {
        if (strcmp(DCX_REFUSED_CONTROLS[i], id) == 0) return true;
    }
    return false;
}

const dcx_control_frame_t *dcx_control_frame_for(const dcx_control_def_t *c, dcx_target_t target)
{
    if (!c) return NULL;
    return target == DCX_TARGET_SIMULATOR ? c->simulator_frame : c->vehicle_frame;
}

const dcx_signal_layout_t *dcx_signal_layout_for(size_t signal, dcx_target_t target)
{
    if (signal >= DCX_SIGNAL_COUNT) return NULL;
    return target == DCX_TARGET_SIMULATOR ? DCX_SIGNALS[signal].simulator : DCX_SIGNALS[signal].vehicle;
}

bool dcx_signal_decode(const dcx_signal_layout_t *l, const uint8_t *data, uint8_t dlc, double *out)
{
    if (!l || l->length == 0 || l->length > 64) return false;
    size_t nbytes = ((size_t)l->bit + l->length + 7u) / 8u;
    if (nbytes > 8 || (size_t)l->byte + nbytes > dlc) return false;
    uint64_t acc = 0;
    for (size_t i = 0; i < nbytes; i++) {
        size_t idx = l->little_endian ? l->byte + nbytes - 1 - i : l->byte + i;
        acc = (acc << 8) | data[idx];
    }
    acc >>= l->bit;
    uint64_t mask = l->length < 64 ? (UINT64_C(1) << l->length) - 1u : ~UINT64_C(0);
    acc &= mask;
    double raw = (double)acc;
    if (l->is_signed && l->length < 64 && ((acc >> (l->length - 1)) & 1u)) {
        raw = (double)(int64_t)(acc | ~mask); /* sign-extend two's complement */
    }
    *out = raw * l->scale + l->offset;
    return true;
}

const char *dcx_control_check_frame(const dcx_control_frame_t *f, bool real)
{
    if (!f) return "ingen melding tatt opp";
    if (f->can_id > 0x7FFu) return "bare 11-bit ID";
    if (f->can_id >= 0x700u) return "diagnose-ID-er (0x700-0x7FF) kan ikke sendes som styring";
    if (f->len > 8) return "mer enn 8 byte";
    if (f->bus != DCX_CAN_HS && f->bus != DCX_CAN_MS) return "ukjent buss";
    if (f->repeat < 1 || f->repeat > 10) return "1-10 repetisjoner";
    if (f->repeat > 1 && f->interval_ms < 20) return "minst 20 ms mellom repetisjoner";
    if (real) {
        if (f->counter_or_checksum == DCX_FACT_UNKNOWN) return "ukjent om meldingen har teller eller sjekksum";
        if (f->counter_or_checksum != DCX_FACT_NO) return "meldingen har teller eller sjekksum";
        if (f->other_sender == DCX_FACT_UNKNOWN) return "ukjent om en annen modul sender samme ID";
        if (f->other_sender != DCX_FACT_NO) return "en annen modul sender samme ID";
    }
    return NULL;
}

typedef struct {
    const char *name;
    dcx_signal_id_t signal;
} precondition_t;

static const precondition_t PRECONDITIONS[] = {
    {"speed_zero", DCX_SIG_VEHICLE_SPEED}, {"gear_park", DCX_SIG_GEAR_POSITION},
    {"epb_applied", DCX_SIG_EPB_STATE},    {"ignition_on", DCX_SIG_IGNITION_STATE},
    {"engine_running", DCX_SIG_ENGINE_RPM},
};

static bool precondition_test(dcx_signal_id_t signal, double v)
{
    switch (signal) {
    case DCX_SIG_VEHICLE_SPEED:
        return v <= SPEED_ZERO_KMH;
    case DCX_SIG_GEAR_POSITION:
        return (int)v == 0;
    case DCX_SIG_EPB_STATE:
        return (int)v == 1;
    case DCX_SIG_IGNITION_STATE:
        return (int)v >= 2;
    case DCX_SIG_ENGINE_RPM:
        return v > 400;
    default:
        return false;
    }
}

/* Writes why the precondition fails into out and returns false, or returns true. */
static bool precondition(const char *name, const dcx_signal_state_t *state, dcx_target_t target, uint8_t confirmations,
                         char out[DCX_CONTROL_TEXT_LEN])
{
    if (strcmp(name, "outdoors_confirmed") == 0) {
        if (confirmations & DCX_CONFIRM_OUTDOORS) return true;
        snprintf(out, DCX_CONTROL_TEXT_LEN, "du må bekrefte at bilen står ute");
        return false;
    }
    const precondition_t *p = NULL;
    for (size_t i = 0; i < sizeof PRECONDITIONS / sizeof PRECONDITIONS[0]; i++) {
        if (strcmp(PRECONDITIONS[i].name, name) == 0) p = &PRECONDITIONS[i];
    }
    if (!p) {
        snprintf(out, DCX_CONTROL_TEXT_LEN, "ukjent forutsetning %s", name);
        return false;
    }
    const char *sig = DCX_SIGNALS[p->signal].id;
    const dcx_signal_value_t *v = state ? &state->v[p->signal] : NULL;
    if (!v || !v->present) {
        snprintf(out, DCX_CONTROL_TEXT_LEN, "%s er ikke målt", sig);
        return false;
    }
    if (!dcx_signal_trusted(target, v->verification)) {
        snprintf(out, DCX_CONTROL_TEXT_LEN, "%s er ikke verifisert (%s)", sig, dcx_verification_name(v->verification));
        return false;
    }
    if (precondition_test(p->signal, v->value)) return true;
    snprintf(out, DCX_CONTROL_TEXT_LEN, "%s er ikke oppfylt", name);
    return false;
}

static void deny(dcx_control_decision_t *out, const char *reason)
{
    out->allowed = false;
    snprintf(out->reason, sizeof out->reason, "%s", reason);
}

void dcx_control_evaluate(const char *control_id, dcx_target_t target, const dcx_signal_state_t *state, bool confirmed,
                          uint8_t confirmations, uint32_t now_ms, const dcx_control_last_t *last_sent,
                          dcx_control_decision_t *out)
{
    memset(out, 0, sizeof *out);
    if (!control_id || refused(control_id)) {
        deny(out, control_id ? "avvist i policy v2" : "ukjent styrefunksjon");
        return;
    }
    size_t idx = 0;
    const dcx_control_def_t *c = dcx_control_find(control_id, &idx);
    if (!c) {
        deny(out, "ukjent styrefunksjon");
        return;
    }
    if (strcmp(c->kind, "automation") == 0) {
        deny(out, "automatikk sender via sin handling, ikke direkte");
        return;
    }
    if (target != DCX_TARGET_SIMULATOR) {
        if (strcmp(c->method, "driver_request") != 0) {
            out->allowed = false;
            snprintf(out->reason, sizeof out->reason, "metoden '%s' er ikke implementert", c->method);
            return;
        }
        uint8_t needed = target == DCX_TARGET_VEHICLE ? 3 : 2;
        if (c->status_rank < needed) {
            out->allowed = false;
            snprintf(out->reason, sizeof out->reason, "status '%s' er for lav for %s", c->status,
                     dcx_target_name(target));
            return;
        }
    }
    const char *problem = dcx_control_check_frame(dcx_control_frame_for(c, target), target != DCX_TARGET_SIMULATOR);
    if (problem) {
        deny(out, problem);
        return;
    }
    char why[DCX_CONTROL_TEXT_LEN];
    for (uint8_t i = 0; i < c->n_preconditions; i++) {
        if (precondition(c->preconditions[i], state, target, confirmations, why)) continue;
        if (out->n_failed < DCX_CONTROL_MAX_FAILED) memcpy(out->failed[out->n_failed++], why, sizeof why);
    }
    if (out->n_failed) {
        deny(out, "forutsetning ikke oppfylt");
        return;
    }
    if (!confirmed) {
        deny(out, "mangler bekreftelse fra deg");
        return;
    }
    if (last_sent && last_sent[idx].sent && (uint32_t)(now_ms - last_sent[idx].at_ms) < DCX_CONTROL_MIN_REPEAT_MS) {
        deny(out, "sendt for under 2 s siden");
        return;
    }
    out->allowed = true;
    snprintf(out->reason, sizeof out->reason, "tillatt");
}

size_t dcx_control_message(const dcx_control_decision_t *d, char *out, size_t cap)
{
    if (!cap) return 0;
    int n = snprintf(out, cap, "%s", d->reason);
    for (uint8_t i = 0; i < d->n_failed && n >= 0 && (size_t)n < cap; i++) {
        n += snprintf(out + n, cap - (size_t)n, "%s%s", i == 0 ? ": " : "; ", d->failed[i]);
    }
    if (n < 0) {
        out[0] = '\0';
        return 0;
    }
    return (size_t)n < cap ? (size_t)n : cap - 1;
}
