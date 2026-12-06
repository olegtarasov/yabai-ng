#ifndef INDICATOR_BAR_FONT_H
#define INDICATOR_BAR_FONT_H

#import <AppKit/AppKit.h>
#include <stdbool.h>

bool indicator_bar_font_available(void);
NSAttributedString *indicator_bar_app_icon(NSString *app_name, CGFloat point_size);

#endif
