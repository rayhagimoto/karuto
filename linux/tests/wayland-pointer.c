/* Send input to the private headless Sway seat over wlr-virtual-pointer. */
#include <linux/input-event-codes.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <wayland-client.h>

enum pointer_request {
    MOTION,
    MOTION_ABSOLUTE,
    BUTTON,
    AXIS,
    FRAME,
};

static const struct wl_message pointer_requests[] = {
    [MOTION] = {"motion", "uff", NULL},
    [MOTION_ABSOLUTE] = {"motion_absolute", "uuuuu", NULL},
    [BUTTON] = {"button", "uuu", NULL},
    [AXIS] = {"axis", "uuf", NULL},
    [FRAME] = {"frame", "", NULL},
};
static const struct wl_interface pointer_interface = {
    .name = "zwlr_virtual_pointer_v1",
    .version = 1,
    .method_count = sizeof(pointer_requests) / sizeof(*pointer_requests),
    .methods = pointer_requests,
};

/* This client only uses create_virtual_pointer from the wlr protocol. */
static const struct wl_interface *create_pointer_types[] = {
    &wl_seat_interface, &pointer_interface,
};
static const struct wl_message manager_requests[] = {
    {"create_virtual_pointer", "?on", create_pointer_types},
};
static const struct wl_interface manager_interface = {
    .name = "zwlr_virtual_pointer_manager_v1",
    .version = 1,
    .method_count = 1,
    .methods = manager_requests,
};

static void announce(void *data, struct wl_registry *registry, uint32_t name,
                     const char *interface, uint32_t version) {
    struct wl_proxy **manager = data;
    (void)version;
    if (strcmp(interface, manager_interface.name) == 0) {
        *manager = wl_registry_bind(registry, name, &manager_interface, 1);
    }
}

static void remove_global(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data;
    (void)registry;
    (void)name;
}

static int send_input(struct wl_proxy *pointer, const char *line) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) < 0) {
        return -1;
    }
    uint32_t milliseconds = now.tv_sec * 1000ULL + now.tv_nsec / 1000000;
    unsigned int x, y, width, height;
    if (sscanf(line, "move %u %u %u %u", &x, &y, &width, &height) == 4) {
        wl_proxy_marshal(pointer, MOTION_ABSOLUTE, milliseconds, x, y, width, height);
    } else if (strcmp(line, "down\n") == 0) {
        wl_proxy_marshal(pointer, BUTTON, milliseconds, BTN_LEFT, WL_POINTER_BUTTON_STATE_PRESSED);
    } else if (strcmp(line, "up\n") == 0) {
        wl_proxy_marshal(pointer, BUTTON, milliseconds, BTN_LEFT, WL_POINTER_BUTTON_STATE_RELEASED);
    } else {
        return -1;
    }
    wl_proxy_marshal(pointer, FRAME);
    return 0;
}

int main(void) {
    static const struct wl_registry_listener listener = {announce, remove_global};
    struct wl_display *display = wl_display_connect(NULL);
    if (!display) {
        fputs("Cannot connect the test pointer to Wayland\n", stderr);
        return 1;
    }
    struct wl_proxy *manager = NULL;
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &listener, &manager);
    if (wl_display_roundtrip(display) < 0 || !manager) {
        fputs("Missing wlr virtual pointer manager\n", stderr);
        return 1;
    }
    struct wl_proxy *pointer = wl_proxy_marshal_flags(manager, 0, &pointer_interface,
                                                     1, 0, NULL, NULL);
    if (!pointer || wl_display_roundtrip(display) < 0) {
        fputs("Cannot add the test pointer to the headless seat\n", stderr);
        return 1;
    }
    char line[128];
    while (fgets(line, sizeof(line), stdin)) {
        if (send_input(pointer, line) < 0 || wl_display_roundtrip(display) < 0) {
            fputs("Cannot send test pointer input\n", stderr);
            return 1;
        }
    }
    wl_display_disconnect(display);
    return 0;
}
