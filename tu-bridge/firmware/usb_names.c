// USB product name. Linux uses it for the ALSA card id ("BrickBridge"), which is
// how BrickCollider tells the bridge apart from the knob controller.
#include "usb_names.h"

#define PRODUCT_NAME     {'B','r','i','c','k','B','r','i','d','g','e'}
#define PRODUCT_NAME_LEN 11

struct usb_string_descriptor_struct usb_string_product_name = {
  2 + PRODUCT_NAME_LEN * 2,
  3,
  PRODUCT_NAME
};
