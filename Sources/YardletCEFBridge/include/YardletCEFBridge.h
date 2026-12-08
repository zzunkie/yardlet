#ifndef YARDLET_CEF_BRIDGE_H
#define YARDLET_CEF_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#if defined(__OBJC__)
#import "YardletBrowserHostApplication.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

void yardlet_host_input_began(void);
void yardlet_host_input_ended(void);

int yardlet_cef_open_blocked_popup(int opener_tab, int popup_tab);
void yardlet_cef_popup_permission(int tab, int allowed, const char *expected_url);

typedef enum {
    YardletCEFEventContextInitialized = 1,
    YardletCEFEventAfterCreated = 2,
    YardletCEFEventBeforeClose = 3,
    YardletCEFEventAddress = 4,
    YardletCEFEventTitle = 5,
    YardletCEFEventLoadingState = 6,
    YardletCEFEventLoadEnd = 7,
    YardletCEFEventLoadError = 8,
    YardletCEFEventConsole = 9,
    YardletCEFEventPopupBlocked = 10,
    YardletCEFEventPopupShow = 11,
    YardletCEFEventCursor = 12,
    YardletCEFEventTooltip = 13,
    YardletCEFEventNavigationBlocked = 14,
    YardletCEFEventPageCrashed = 15,
    YardletCEFEventDialogReset = 16,
    YardletCEFEventDragOperation = 17,
    YardletCEFEventResponsiveness = 18,
    YardletCEFEventCookiesCopied = 19,
    YardletCEFEventProfileReady = 20,
    YardletCEFEventPasswordField = 21,
    YardletCEFEventPopupOpened = 22,
    YardletCEFEventExternalProtocol = 23,
    YardletCEFEventDocumentStart = 24,
    YardletCEFEventPageState = 25,
    YardletCEFEventDiscarded = 26,
    YardletCEFEventFilledValueBlocked = 27,
    YardletCEFEventPopupRetained = 28,
    YardletCEFEventPopupPermission = 29,
    YardletCEFEventPopupRemoved = 30,
    YardletCEFEventPopupRetry = 31,
    YardletCEFEventNavigationRequest = 32,
    YardletCEFEventEditableField = 33,
    YardletCEFEventStatusMessage = 34,
    YardletCEFEventZoom = 35,
    YardletCEFEventDevToolsWindow = 36,
    YardletCEFEventAudible = 37
} YardletCEFEvent;

enum {
    YardletPageStatePlaying = 1,
    YardletPageStateEdited = 2,
    YardletPageStateMedia = 4,
    YardletPageStateMain = 8,
    YardletPageStateShared = 16,
    YardletPageStateUnknown = 32
};

typedef struct {
    double audibleAgo;
    int capturing;
    int postData;
    int loading;
    int notifications;
    int pdf;
    int muted;
} YardletCEFPageSignals;

typedef struct {
    int commandID;
    int kind;
    int isEnabled;
    int isChecked;
    const char *title;
    int level;
} YardletCEFMenuItem;

typedef struct {
    int typeFlags;
    int mediaType;
    int isEditable;
    const char *linkURL;
    const char *sourceURL;
    const char *selectionText;
} YardletCEFMenuContext;

typedef struct {
    int x, y, width, height;
} YardletCEFRect;

typedef struct {
    void (*event)(int tab, int event, const char *text, const char *detail, int number);
    void (*devTools)(int tab, const char *message, size_t length);
    void (*paint)(int tab, int layer, const void *buffer, int width, int height);
    void (*acceleratedPaint)(int tab, int layer, void *ioSurface, int format);
    void (*popupRect)(int tab, YardletCEFRect rect);
    void (*contextMenu)(int tab, int menuID, int x, int y, const YardletCEFMenuItem *items, int count,
                        const YardletCEFMenuContext *context);
    void (*compositionBounds)(int tab, const YardletCEFRect *rects, int count);
    void (*javaScriptDialog)(int tab, int dialogID, int kind, const char *message,
                             const char *defaultPrompt, const char *origin, int isReload);
    void (*fileDialog)(int tab, int dialogID, int mode, const char *title, const char *defaultPath,
                       const char *const *extensions, int extensionCount);
    char *(*downloadPath)(int tab, int downloadID, const char *suggestedName);
    void (*download)(int tab, int downloadID, int state, const char *path, int64_t received,
                     int64_t total, const char *url);
    void (*findResult)(int tab, int matches, int activeMatch, int isFinal);
    void (*accessibility)(int tab, int kind, const char *json, size_t length);
    void (*scrollOffset)(int tab, double x, double y);
    void (*favicon)(int tab, const char *url, const void *png, size_t length);
    void (*permissionPrompt)(int tab, uint64_t promptID, const char *origin, uint32_t permissions);
    void (*permissionPromptDismissed)(int tab, uint64_t promptID);
    void (*imageCopied)(int tab, const void *png, size_t length);
} YardletCEFCallbacks;

typedef struct {
    const char *frameworkDirectory;
    const char *mainBundlePath;
    const char *helperExecutablePath;
    const char *rootCachePath;
    const char *profilePath;
    const char *locale;
    const char *acceptLanguages;
    const char *logFile;
    int noSandbox;
    const char *extraSwitches;
} YardletCEFConfiguration;

int yardlet_cef_load(const char *frameworkBinaryPath, char *error, size_t errorCapacity);

int yardlet_cef_initialize(const YardletCEFConfiguration *configuration,
                           const YardletCEFCallbacks *callbacks);

void yardlet_cef_run_message_loop(void);
void yardlet_cef_quit_message_loop(void);
void yardlet_cef_shutdown(void);

int yardlet_cef_create_browser(int tab, const char *url, double width, double height, double scale,
                               double screenX, double screenY, int frameRate, int sharedTexture,
                               const char *profilePath,
                               double screenRectX, double screenRectY,
                               double screenRectW, double screenRectH,
                               double availableRectX, double availableRectY,
                               double availableRectW, double availableRectH);
int yardlet_cef_browser_limit(void);
void yardlet_cef_set_browser_limit(int limit);
int yardlet_cef_cancel_waiting_browser(int tab);
void yardlet_cef_set_viewport(int tab, double width, double height, double scale, double screenX,
                              double screenY, int frameRate,
                              double screenRectX, double screenRectY,
                              double screenRectW, double screenRectH,
                              double availableRectX, double availableRectY,
                              double availableRectW, double availableRectH);
void yardlet_cef_close_browser(int tab);
void yardlet_cef_request_close(int tab);
int yardlet_cef_external_scheme_allowed(int tab, const char *origin, const char *scheme);
int yardlet_cef_allow_external_scheme(int tab, const char *origin, const char *scheme);
int yardlet_cef_unresponsive_action(int tab, int terminate);
int yardlet_cef_is_unresponsive(int tab);
int yardlet_cef_open_browser_count(void);
int yardlet_cef_page_signals(int tab, YardletCEFPageSignals *signals);
int yardlet_cef_ask_page_state(int tab, int query);
int yardlet_cef_ask_main_frame(int tab, int query);
int yardlet_cef_discard(int tab);
int yardlet_cef_copy_cookies(int request, const char *fromPath, const char *toPath);
typedef struct {
    const char *name, *value, *domain, *path;
    int secure, httponly, same_site, priority, has_expires;
    int64_t expires;
} YardletCEFCookie;
int yardlet_cef_import_cookies(int request, const char *toPath, const char *const *sites, int siteCount,
                               const YardletCEFCookie *cookies, int count);

void yardlet_cef_load_url(int tab, const char *url);
void yardlet_cef_navigation(int tab, int action);
void yardlet_cef_print(int tab);
void yardlet_cef_copy_image(int tab, const char *url);
void yardlet_cef_save_url(int tab, const char *url);
void yardlet_cef_edit(int tab, int action);
void yardlet_cef_set_focus(int tab, int focused);
void yardlet_cef_set_hidden(int tab, int hidden);
int yardlet_cef_refresh_after_letterbox(int tab);
unsigned yardlet_cef_letterboxed_frames(int tab);

void yardlet_cef_send_mouse(int tab, int kind, int x, int y, int button, int clickCount,
                            uint32_t modifiers);
void yardlet_cef_send_wheel(int tab, int x, int y, int deltaX, int deltaY, uint32_t modifiers);
void yardlet_cef_send_key(int tab, int kind, uint32_t modifiers, int windowsKeyCode,
                          int nativeKeyCode, int isSystemKey, uint16_t character,
                          uint16_t unmodifiedCharacter);

void yardlet_cef_ime_set_composition(int tab, const char *text, const int *underlines,
                                     int underlineCount, int selectionFrom, int selectionTo,
                                     int replacementFrom, int replacementTo);
void yardlet_cef_ime_commit_text(int tab, const char *text, int replacementFrom,
                                 int replacementTo, int relativeCursor);
void yardlet_cef_ime_finish_composing_text(int tab, int keepSelection);
void yardlet_cef_ime_cancel_composition(int tab);

void yardlet_cef_context_menu_result(int menuID, int commandID);

void yardlet_cef_jsdialog_result(int dialogID, int accepted, const char *text);
void yardlet_cef_file_dialog_result(int dialogID, const char *const *paths, int count);
void yardlet_cef_cancel_download(int downloadID);
void yardlet_cef_permission_result(uint64_t promptID, int result);
void yardlet_cef_set_driven_by_agent(int tab, int driven);

void yardlet_cef_zoom(int tab, int action);
void yardlet_cef_set_audio_muted(int tab, int muted);
int yardlet_cef_is_audio_muted(int tab);
void yardlet_cef_find(int tab, const char *text, int forward, int matchCase, int findNext);
void yardlet_cef_stop_finding(int tab, int clearSelection);
void yardlet_cef_drag(int tab, int phase, int x, int y, const char *const *files, int fileCount,
                      uint32_t operations, uint32_t modifiers);

int yardlet_cef_send_devtools_message(int tab, const char *message, size_t length);
int yardlet_cef_show_dev_tools(int tab, int inspect, int x, int y);
void yardlet_cef_close_dev_tools(int tab);
int yardlet_cef_has_dev_tools(int tab);
int yardlet_cef_dev_tools_views(int *tabs, void **views, int capacity);

int yardlet_cef_guard_filled_values(int tab, const char *const *values, int count);

void yardlet_cef_set_accessibility(int tab, int enabled);

#ifdef __cplusplus
}
#endif

#endif
