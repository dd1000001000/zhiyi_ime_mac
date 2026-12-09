// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Chinese lunar calendar (V mode dates), which Windows takes from icu.dll.
#ifndef ZHIYI_CALENDAR_H_
#define ZHIYI_CALENDAR_H_

namespace zhiyi {
namespace platform {

struct ChineseDate {
    int year = 0;  // the Gregorian year the lunar year began in (ICU extended year - 2637)
    int month = 0; // 1..12
    int day = 0;   // 1..30
    bool leap_month = false;
};

// The lunar date at noon UTC of a Gregorian date. False when the system calendar cannot tell.
bool chinese_calendar_date(int year, int month, int day, ChineseDate* date);

} // namespace platform
} // namespace zhiyi

#endif // ZHIYI_CALENDAR_H_
