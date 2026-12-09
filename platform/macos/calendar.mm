// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Foundation, and not CoreFoundation's calendar: only NSDateComponents tells a leap month.

#include <zhiyi/calendar.h>

#import <Foundation/Foundation.h>

namespace zhiyi {
namespace platform {

namespace {

// Days since 1970-01-01 of a Gregorian date.
long days_from_civil(int year, int month, int day) {
    const int y = month <= 2 ? year - 1 : year;
    const int era = (y >= 0 ? y : y - 399) / 400;
    const int yoe = y - era * 400;
    const int doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
    const int doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097L + doe - 719468;
}

} // namespace

bool chinese_calendar_date(int year, int month, int day, ChineseDate* date) {
    @autoreleasepool {
        NSCalendar* calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierChinese];
        if (!calendar) return false;
        calendar.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        NSDate* noon = [NSDate
            dateWithTimeIntervalSince1970:(days_from_civil(year, month, day) + 0.5) * 86400.0];
        NSDateComponents* parts =
            [calendar components:NSCalendarUnitEra | NSCalendarUnitYear | NSCalendarUnitMonth |
                                 NSCalendarUnitDay
                        fromDate:noon];
        // Also false for the day 0 that the system gives in a few far months.
        if (!parts || parts.month < 1 || parts.month > 12 || parts.day < 1 || parts.day > 30) {
            return false;
        }
        // 60-year cycles; the first began in 2637 BC.
        date->year = static_cast<int>((parts.era - 1) * 60 + parts.year - 2637);
        date->month = static_cast<int>(parts.month);
        date->day = static_cast<int>(parts.day);
        date->leap_month = parts.leapMonth;
        return true;
    }
}

} // namespace platform
} // namespace zhiyi
