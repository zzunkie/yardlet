#include "FocusedField.h"
#include "PageState.h"

#include <dlfcn.h>
#include <string.h>

#include "include/capi/cef_app_capi.h"
#include "include/capi/cef_browser_capi.h"
#include "include/capi/cef_dom_capi.h"
#include "include/capi/cef_frame_capi.h"
#include "include/capi/cef_process_message_capi.h"
#include "include/capi/cef_render_process_handler_capi.h"
#include "include/capi/cef_values_capi.h"

static const char kFocusedFieldMessage[] = "YardletFocusedField";
static const char kFocusedFieldQuery[] = "YardletFocusedFieldQuery";

static __typeof__(&cef_process_message_create) p_cef_process_message_create;
static __typeof__(&cef_string_utf8_to_utf16) p_cef_string_utf8_to_utf16;
static __typeof__(&cef_string_utf16_clear) p_cef_string_utf16_clear;
static __typeof__(&cef_string_userfree_utf16_free) p_cef_string_userfree_utf16_free;

#define RELEASE(object)                                           \
    do {                                                          \
        if (object) (object)->base.release(&(object)->base);      \
    } while (0)

static void CEF_CALLBACK static_add_ref(cef_base_ref_counted_t *self) { (void)self; }
static int CEF_CALLBACK static_release(cef_base_ref_counted_t *self) { (void)self; return 0; }
static int CEF_CALLBACK static_has_one_ref(cef_base_ref_counted_t *self) { (void)self; return 1; }
static int CEF_CALLBACK static_has_at_least_one_ref(cef_base_ref_counted_t *self) { (void)self; return 1; }

static void init_base(cef_base_ref_counted_t *base, size_t size) {
    base->size = size;
    base->add_ref = static_add_ref;
    base->release = static_release;
    base->has_one_ref = static_has_one_ref;
    base->has_at_least_one_ref = static_has_at_least_one_ref;
}

enum {
    kFieldNone = 0,
    kFieldText = 1,
    kFieldPassword = 2,
    kFieldEmail = 3,
    kFieldURL = 4,
    kFieldTelephone = 5,
    kFieldNumeric = 6,
    kFieldDecimal = 7,
    kFieldSearch = 8,
};

static int has_attribute(cef_domnode_t *node, const char *name) {
    cef_string_t wanted = {0};
    p_cef_string_utf8_to_utf16(name, strlen(name), &wanted);
    int has = node->has_element_attribute(node, &wanted);
    p_cef_string_utf16_clear(&wanted);
    return has;
}

static int input_mode_kind(cef_domnode_t *node) {
    cef_string_t name = {0};
    p_cef_string_utf8_to_utf16("inputmode", strlen("inputmode"), &name);
    cef_string_userfree_t value = node->get_element_attribute(node, &name);
    p_cef_string_utf16_clear(&name);
    if (value == NULL) return kFieldNone;
    char mode[16] = {0};
    size_t length = 0;
    for (; length < value->length && length < sizeof(mode) - 1; length++) {
        __typeof__(*value->str) c = value->str[length];
        if (c > 0x7f) break;
        mode[length] = (char)((c >= 'A' && c <= 'Z') ? c + ('a' - 'A') : c);
    }
    int complete = length == value->length;
    p_cef_string_userfree_utf16_free(value);
    if (!complete) return kFieldNone;
    static const struct { const char *mode; int kind; } modes[] = {
        {"text", kFieldText}, {"email", kFieldEmail}, {"url", kFieldURL}, {"tel", kFieldTelephone},
        {"numeric", kFieldNumeric}, {"decimal", kFieldDecimal}, {"search", kFieldSearch},
    };
    for (size_t index = 0; index < sizeof(modes) / sizeof(modes[0]); index++) {
        if (strcmp(mode, modes[index].mode) == 0) return modes[index].kind;
    }
    return kFieldNone;
}

static int field_kind(cef_domnode_t *node) {
    if (node == NULL) return kFieldNone;
    int kind = kFieldNone;
    if (node->is_form_control_element(node)) {
        switch (node->get_form_control_element_type(node)) {
        case DOM_FORM_CONTROL_TYPE_INPUT_PASSWORD: kind = kFieldPassword; break;
        case DOM_FORM_CONTROL_TYPE_INPUT_TEXT:
        case DOM_FORM_CONTROL_TYPE_TEXT_AREA: kind = kFieldText; break;
        case DOM_FORM_CONTROL_TYPE_INPUT_EMAIL: kind = kFieldEmail; break;
        case DOM_FORM_CONTROL_TYPE_INPUT_URL: kind = kFieldURL; break;
        case DOM_FORM_CONTROL_TYPE_INPUT_TELEPHONE: kind = kFieldTelephone; break;
        case DOM_FORM_CONTROL_TYPE_INPUT_NUMBER: kind = kFieldNumeric; break;
        case DOM_FORM_CONTROL_TYPE_INPUT_SEARCH: kind = kFieldSearch; break;
        default: break;
        }
        if (kind != kFieldNone && kind != kFieldPassword
            && (!node->is_editable(node) || has_attribute(node, "readonly") || has_attribute(node, "disabled"))) {
            kind = kFieldNone;
        }
    } else if (node->is_element(node) && node->is_editable(node)) {
        kind = kFieldText;
    }
    if (kind != kFieldNone && kind != kFieldPassword) {
        int mode = input_mode_kind(node);
        if (mode != kFieldNone) kind = mode;
    }
    RELEASE(node);
    return kind;
}

static void report(cef_frame_t *frame, int kind, int focus_moved) {
    if (frame == NULL) return;
    cef_string_t name = {0};
    p_cef_string_utf8_to_utf16(kFocusedFieldMessage, strlen(kFocusedFieldMessage), &name);
    cef_process_message_t *message = p_cef_process_message_create(&name);
    p_cef_string_utf16_clear(&name);
    if (message == NULL) return;
    cef_list_value_t *arguments = message->get_argument_list(message);
    if (arguments) {
        arguments->set_bool(arguments, 0, kind == kFieldPassword);
        arguments->set_int(arguments, 1, kind);
        arguments->set_bool(arguments, 2, focus_moved);
    }
    RELEASE(arguments);
    frame->send_process_message(frame, PID_BROWSER, message);
}

static void CEF_CALLBACK render_on_focused_node_changed(cef_render_process_handler_t *self, cef_browser_t *browser,
                                                        cef_frame_t *frame, cef_domnode_t *node) {
    (void)self;
    report(frame, field_kind(node), 1);
    RELEASE(frame);
    RELEASE(browser);
}

static int g_visited_kind;

static void CEF_CALLBACK visit_focused_field(cef_domvisitor_t *self, cef_domdocument_t *document) {
    (void)self;
    g_visited_kind = document ? field_kind(document->get_focused_node(document)) : kFieldNone;
    RELEASE(document);
}

static cef_domvisitor_t g_visitor;

static int message_is(cef_process_message_t *message, const char *expected) {
    cef_string_userfree_t name = message->get_name(message);
    cef_string_t wanted = {0};
    p_cef_string_utf8_to_utf16(expected, strlen(expected), &wanted);
    int same = name != NULL && name->length == wanted.length
        && memcmp(name->str, wanted.str, wanted.length * sizeof(*wanted.str)) == 0;
    p_cef_string_utf16_clear(&wanted);
    if (name) p_cef_string_userfree_utf16_free(name);
    return same;
}

static int CEF_CALLBACK render_on_process_message_received(cef_render_process_handler_t *self, cef_browser_t *browser,
                                                           cef_frame_t *frame, cef_process_id_t source_process,
                                                           cef_process_message_t *message) {
    (void)self;
    int handled = 0;
    if (source_process == PID_BROWSER && yardlet_page_state_message(browser, frame, message)) {
        handled = 1;
    } else if (source_process == PID_BROWSER && frame != NULL && message != NULL && message_is(message, kFocusedFieldQuery)) {
        handled = 1;
        g_visited_kind = kFieldNone;
        frame->visit_dom(frame, &g_visitor);
        report(frame, g_visited_kind, 0);
    }
    RELEASE(message);
    RELEASE(frame);
    RELEASE(browser);
    return handled;
}

static void CEF_CALLBACK render_on_browser_created(cef_render_process_handler_t *self, cef_browser_t *browser,
                                                   cef_dictionary_value_t *extra_info) {
    (void)self;
    yardlet_page_state_browser_created(browser);
    RELEASE(extra_info);
    RELEASE(browser);
}

static void CEF_CALLBACK render_on_browser_destroyed(cef_render_process_handler_t *self, cef_browser_t *browser) {
    (void)self;
    yardlet_page_state_browser_destroyed(browser);
    RELEASE(browser);
}

static cef_render_process_handler_t g_render_process_handler;
static cef_app_t g_app;

static cef_render_process_handler_t *CEF_CALLBACK app_get_render_process_handler(cef_app_t *self) {
    (void)self;
    return &g_render_process_handler;
}

cef_app_t *yardlet_helper_app(void *framework) {
    p_cef_process_message_create = (__typeof__(p_cef_process_message_create))dlsym(framework, "cef_process_message_create");
    p_cef_string_utf8_to_utf16 = (__typeof__(p_cef_string_utf8_to_utf16))dlsym(framework, "cef_string_utf8_to_utf16");
    p_cef_string_utf16_clear = (__typeof__(p_cef_string_utf16_clear))dlsym(framework, "cef_string_utf16_clear");
    p_cef_string_userfree_utf16_free =
        (__typeof__(p_cef_string_userfree_utf16_free))dlsym(framework, "cef_string_userfree_utf16_free");
    if (!p_cef_process_message_create || !p_cef_string_utf8_to_utf16 || !p_cef_string_utf16_clear
        || !p_cef_string_userfree_utf16_free || !yardlet_page_state_init(framework)) {
        return NULL;
    }
    memset(&g_visitor, 0, sizeof(g_visitor));
    init_base(&g_visitor.base, sizeof(g_visitor));
    g_visitor.visit = visit_focused_field;

    memset(&g_render_process_handler, 0, sizeof(g_render_process_handler));
    init_base(&g_render_process_handler.base, sizeof(g_render_process_handler));
    g_render_process_handler.on_focused_node_changed = render_on_focused_node_changed;
    g_render_process_handler.on_process_message_received = render_on_process_message_received;
    g_render_process_handler.on_browser_created = render_on_browser_created;
    g_render_process_handler.on_browser_destroyed = render_on_browser_destroyed;

    memset(&g_app, 0, sizeof(g_app));
    init_base(&g_app.base, sizeof(g_app));
    g_app.get_render_process_handler = app_get_render_process_handler;
    return &g_app;
}
