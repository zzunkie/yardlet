#ifndef YARDLET_HELPER_PAGE_STATE_H
#define YARDLET_HELPER_PAGE_STATE_H

#include "include/capi/cef_browser_capi.h"
#include "include/capi/cef_frame_capi.h"
#include "include/capi/cef_process_message_capi.h"

int yardlet_page_state_init(void *framework);
void yardlet_page_state_browser_created(cef_browser_t *browser);
void yardlet_page_state_browser_destroyed(cef_browser_t *browser);
int yardlet_page_state_message(cef_browser_t *browser, cef_frame_t *frame, cef_process_message_t *message);

#endif
