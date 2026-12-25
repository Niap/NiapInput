#include "rime_shim.h"
#include "rime_api.h"
#include <stdlib.h>
#include <string.h>

static char *dup_cstr(const char *s) {
    if (!s) return NULL;
    size_t len = strlen(s);
    char *copy = (char *)malloc(len + 1);
    if (copy) {
        memcpy(copy, s, len + 1);
    }
    return copy;
}

bool niap_rime_init(const char *shared_data_dir,
                    const char *user_data_dir,
                    const char *log_dir) {
    RimeApi *api = rime_get_api();
    if (!api) return false;

    RIME_STRUCT(RimeTraits, traits);
    traits.shared_data_dir = shared_data_dir;
    traits.user_data_dir = user_data_dir;
    traits.distribution_name = "NiapInput";
    traits.distribution_code_name = "NiapInput";
    traits.distribution_version = "0.1.0";
    traits.app_name = "rime.niap";
    traits.min_log_level = 2; // ERROR only to avoid noisy logs
    traits.log_dir = log_dir ? log_dir : "";

    api->setup(&traits);
    api->initialize(&traits);
    if (api->start_maintenance(False)) {
        api->join_maintenance_thread();
    }
    return true;
}

void niap_rime_deploy_sync(void) {
    RimeApi *api = rime_get_api();
    if (!api) return;
    if (api->start_maintenance(True)) {
        api->join_maintenance_thread();
    }
}

void niap_rime_finalize(void) {
    RimeApi *api = rime_get_api();
    if (!api) return;
    api->finalize();
}

uintptr_t niap_rime_create_session(void) {
    RimeApi *api = rime_get_api();
    if (!api) return 0;
    return (uintptr_t)api->create_session();
}

void niap_rime_destroy_session(uintptr_t session_id) {
    RimeApi *api = rime_get_api();
    if (!api || session_id == 0) return;
    api->destroy_session((RimeSessionId)session_id);
}

bool niap_rime_select_schema(uintptr_t session_id, const char *schema_id) {
    RimeApi *api = rime_get_api();
    if (!api || session_id == 0 || !schema_id) return false;
    return api->select_schema((RimeSessionId)session_id, schema_id) != False;
}

bool niap_rime_process_key(uintptr_t session_id, int keycode, int mask) {
    RimeApi *api = rime_get_api();
    if (!api || session_id == 0) return false;
    return api->process_key((RimeSessionId)session_id, keycode, mask) != False;
}

bool niap_rime_select_candidate_on_current_page(uintptr_t session_id, size_t index) {
    RimeApi *api = rime_get_api();
    if (!api || session_id == 0) return false;
    return api->select_candidate_on_current_page((RimeSessionId)session_id, index) != False;
}

bool niap_rime_highlight_candidate_on_current_page(uintptr_t session_id, size_t index) {
    RimeApi *api = rime_get_api();
    if (!api || session_id == 0) return false;
    if (RIME_API_AVAILABLE(api, highlight_candidate_on_current_page)) {
        return api->highlight_candidate_on_current_page((RimeSessionId)session_id, index) != False;
    }
    return false;
}

bool niap_rime_change_page(uintptr_t session_id, bool backward) {
    RimeApi *api = rime_get_api();
    if (!api || session_id == 0) return false;
    if (RIME_API_AVAILABLE(api, change_page)) {
        return api->change_page((RimeSessionId)session_id, backward ? True : False) != False;
    }
    return false;
}

bool niap_rime_commit_composition(uintptr_t session_id) {
    RimeApi *api = rime_get_api();
    if (!api || session_id == 0) return false;
    return api->commit_composition((RimeSessionId)session_id) != False;
}

void niap_rime_clear_composition(uintptr_t session_id) {
    RimeApi *api = rime_get_api();
    if (!api || session_id == 0) return;
    api->clear_composition((RimeSessionId)session_id);
}

char *niap_rime_take_commit(uintptr_t session_id) {
    RimeApi *api = rime_get_api();
    if (!api || session_id == 0) return NULL;
    RIME_STRUCT(RimeCommit, commit);
    if (!api->get_commit((RimeSessionId)session_id, &commit)) {
        return NULL;
    }
    char *result = dup_cstr(commit.text);
    api->free_commit(&commit);
    return result;
}

void niap_rime_free_string(char *s) {
    if (s) free(s);
}

bool niap_rime_get_context(uintptr_t session_id, NiapRimeContextSnapshot *out_ctx) {
    if (!out_ctx) return false;
    memset(out_ctx, 0, sizeof(NiapRimeContextSnapshot));

    RimeApi *api = rime_get_api();
    if (!api || session_id == 0) return false;

    RIME_STRUCT(RimeStatus, status);
    if (api->get_status((RimeSessionId)session_id, &status)) {
        out_ctx->is_composing = (status.is_composing != False);
        api->free_status(&status);
    }

    RIME_STRUCT(RimeContext, ctx);
    if (!api->get_context((RimeSessionId)session_id, &ctx)) {
        return false;
    }

    out_ctx->preedit = dup_cstr(ctx.composition.preedit);
    out_ctx->commit_text_preview = dup_cstr(ctx.commit_text_preview);
    out_ctx->cursor_pos = ctx.composition.cursor_pos;
    out_ctx->page_no = ctx.menu.page_no;
    out_ctx->page_size = ctx.menu.page_size;
    out_ctx->is_last_page = (ctx.menu.is_last_page != False);
    out_ctx->highlighted_index = ctx.menu.highlighted_candidate_index;
    out_ctx->num_candidates = ctx.menu.num_candidates;

    if (ctx.menu.num_candidates > 0 && ctx.menu.candidates) {
        out_ctx->candidates = (NiapRimeCandidate *)calloc((size_t)ctx.menu.num_candidates, sizeof(NiapRimeCandidate));
        if (out_ctx->candidates) {
            for (int i = 0; i < ctx.menu.num_candidates; i++) {
                out_ctx->candidates[i].text = dup_cstr(ctx.menu.candidates[i].text);
                out_ctx->candidates[i].comment = dup_cstr(ctx.menu.candidates[i].comment);
            }
        }
    }

    api->free_context(&ctx);
    return true;
}

void niap_rime_free_context(NiapRimeContextSnapshot *ctx) {
    if (!ctx) return;
    free(ctx->preedit);
    free(ctx->commit_text_preview);
    if (ctx->candidates) {
        for (int i = 0; i < ctx->num_candidates; i++) {
            free(ctx->candidates[i].text);
            free(ctx->candidates[i].comment);
        }
        free(ctx->candidates);
    }
    memset(ctx, 0, sizeof(NiapRimeContextSnapshot));
}
