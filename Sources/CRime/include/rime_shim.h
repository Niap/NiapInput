#ifndef NIAP_RIME_SHIM_H
#define NIAP_RIME_SHIM_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char *text;
    char *comment;
} NiapRimeCandidate;

typedef struct {
    bool is_composing;
    char *preedit;
    char *commit_text_preview;
    int cursor_pos;
    int page_no;
    int page_size;
    bool is_last_page;
    int highlighted_index;
    int num_candidates;
    NiapRimeCandidate *candidates;
} NiapRimeContextSnapshot;

bool niap_rime_init(const char *shared_data_dir,
                    const char *user_data_dir,
                    const char *log_dir);
void niap_rime_finalize(void);
void niap_rime_deploy_sync(void);

uintptr_t niap_rime_create_session(void);
void niap_rime_destroy_session(uintptr_t session_id);
bool niap_rime_select_schema(uintptr_t session_id, const char *schema_id);

bool niap_rime_process_key(uintptr_t session_id, int keycode, int mask);
bool niap_rime_select_candidate_on_current_page(uintptr_t session_id, size_t index);
bool niap_rime_highlight_candidate_on_current_page(uintptr_t session_id, size_t index);
bool niap_rime_change_page(uintptr_t session_id, bool backward);
bool niap_rime_commit_composition(uintptr_t session_id);
void niap_rime_clear_composition(uintptr_t session_id);

/// Caller must free returned string via niap_rime_free_string().
char *niap_rime_take_commit(uintptr_t session_id);
void niap_rime_free_string(char *s);

/// Caller must free snapshot via niap_rime_free_context().
bool niap_rime_get_context(uintptr_t session_id, NiapRimeContextSnapshot *out_ctx);
void niap_rime_free_context(NiapRimeContextSnapshot *ctx);

#ifdef __cplusplus
}
#endif

#endif /* NIAP_RIME_SHIM_H */
