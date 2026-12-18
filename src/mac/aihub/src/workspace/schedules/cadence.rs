//! Paseo five-field cron. Work in UTC minutes so a repeated local time can
//! match twice and a missing local time never gets silently shifted forward.
use crate::{Res, V};
use core_foundation::{
    array::CFArray,
    base::TCFType,
    date::kCFAbsoluteTimeIntervalSince1970,
    string::{kCFCompareCaseInsensitive, CFString, CFStringCompare},
    timezone::{
        CFTimeZone, CFTimeZoneCopyKnownNames, CFTimeZoneCreateWithName, CFTimeZoneGetSecondsFromGMT,
    },
};
use time::{Date, OffsetDateTime};

const INVALID: &str = "AI_SCHEDULE_CADENCE";
const TIMEZONE: &str = "AI_SCHEDULE_TIMEZONE";
const MINUTE: i64 = 60_000;
const DAY: i64 = 1440;
const GREGORIAN_DAYS: i64 = 146_097;
const UNIX_DAY: i32 = OffsetDateTime::UNIX_EPOCH.date().to_julian_day();

pub(super) fn next(cadence: &V, after_ms: i64) -> Res<i64> {
    let timestamp = |ms: i64| {
        OffsetDateTime::from_unix_timestamp(ms.div_euclid(1000))
            .map(|_| ms)
            .map_err(|_| INVALID.to_owned())
    };
    timestamp(after_ms)?;
    let result = match cadence["type"].as_str() {
        Some("every") => {
            let interval = cadence["everyMs"]
                .as_i64()
                .filter(|n| *n >= MINUTE)
                .ok_or(INVALID)?;
            after_ms.checked_add(interval).ok_or(INVALID)?
        }
        Some("cron") => {
            let cron = cadence["expression"]
                .as_str()
                .and_then(Cron::parse)
                .ok_or(INVALID)?;
            let name = match cadence.get("timezone") {
                None => "",
                Some(v) => v.as_str().ok_or(TIMEZONE)?.trim(),
            };
            let zone = Zone::parse(name).ok_or(TIMEZONE)?;
            cron.after(after_ms.div_euclid(MINUTE) + 1, &zone)
                .ok_or(INVALID)?
                * MINUTE
        }
        _ => return Err(INVALID.into()),
    };
    timestamp(result)
}

enum Zone {
    Fixed(i64),
    Named(CFTimeZone),
}

impl Zone {
    fn parse(name: &str) -> Option<Self> {
        // Like Paseo, use UTC when the wire format omits the zone. The
        // desktop picker supplies the Mac's IANA name for local schedules.
        if name.is_empty() || name.eq_ignore_ascii_case("UTC") || name.eq_ignore_ascii_case("GMT") {
            return Some(Self::Fixed(0));
        }
        if name.len() > 128 || !name.is_ascii() {
            return None;
        }
        if name.starts_with(['+', '-']) {
            let value = &name[1..];
            let (hour, minute) = match value.len() {
                2 => (value, "00"),
                4 => value.split_at(2),
                5 if value.as_bytes()[2] == b':' => (&value[..2], &value[3..]),
                _ => return None,
            };
            let offset = number(hour, 0, 23)? * 60 + number(minute, 0, 59)?;
            return Some(Self::Fixed(if name.starts_with('-') {
                -offset
            } else {
                offset
            }));
        }
        // Do not let a supplied zone become a path or abbreviation lookup.
        if name.split('/').any(str::is_empty)
            || (!name.contains('/')
                && name.contains(['+', '-'])
                && !matches!(name, "GMT+0" | "GMT-0"))
            || !name
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"_+-/".contains(&b))
        {
            return None;
        }
        let name = CFString::new(name);
        // SAFETY: CFTimeZoneCopyKnownNames contains CFString objects. Keep
        // the array alive through the call and adopt only Create/Copy results.
        unsafe {
            let mut zone =
                CFTimeZoneCreateWithName(std::ptr::null(), name.as_concrete_TypeRef(), 0);
            // Intl accepts case-insensitive IANA names. Only consult the
            // catalog on a miss, never on the usual canonical-name path.
            if zone.is_null() {
                let names = CFTimeZoneCopyKnownNames();
                if names.is_null() {
                    return None;
                }
                let names = CFArray::<CFString>::wrap_under_create_rule(names);
                let item = names.iter().find(|item| {
                    CFStringCompare(
                        item.as_concrete_TypeRef(),
                        name.as_concrete_TypeRef(),
                        kCFCompareCaseInsensitive,
                    ) == core_foundation::base::CFComparisonResult::EqualTo
                })?;
                zone = CFTimeZoneCreateWithName(std::ptr::null(), item.as_concrete_TypeRef(), 0);
                if zone.is_null() {
                    return None;
                }
            }
            Some(Self::Named(CFTimeZone::wrap_under_create_rule(zone)))
        }
    }

    fn offset(&self, utc: i64) -> i64 {
        match self {
            Self::Fixed(offset) => *offset,
            // SAFETY: the owned CFTimeZone remains alive for the call.
            Self::Named(zone) => unsafe {
                let instant = (utc * 60) as f64 - kCFAbsoluteTimeIntervalSince1970;
                (CFTimeZoneGetSecondsFromGMT(zone.as_concrete_TypeRef(), instant) as i64)
                    .div_euclid(60)
            },
        }
    }
}

fn number(s: &str, min: i64, max: i64) -> Option<i64> {
    if !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    s.parse::<i64>().ok().filter(|n| (min..=max).contains(n))
}

// Each field fits in a machine word. Support lists, ranges and steps on
// wildcards/ranges, with the same strict step syntax as Paseo's validator.
fn field(s: &str, min: i64, max: i64) -> Option<u64> {
    let mut mask = 0;
    for part in s.split(',') {
        let (base, step) = match part.split_once('/') {
            Some((base, step)) if !step.starts_with('0') => {
                (base, number(step, 1, i64::MAX)?.min(60))
            }
            Some(_) => return None,
            None => (part, 1),
        };
        let (start, end) = if base == "*" {
            (min, max)
        } else if let Some((a, b)) = base.split_once('-') {
            (number(a, min, max)?, number(b, min, max)?)
        } else {
            if base != part {
                return None;
            }
            let n = number(base, min, max)?;
            (n, n)
        };
        if start > end {
            return None;
        }
        for n in (start..=end).step_by(step as usize) {
            mask |= 1u64 << n
        }
    }
    Some(mask)
}

struct Cron {
    minutes: u64,
    hours: u64,
    days: u64,
    months: u64,
    weekdays: u64,
    either_day: bool,
}

impl Cron {
    fn parse(expr: &str) -> Option<Self> {
        if expr.len() > 1024 {
            return None;
        }
        let mut fields = expr.split_whitespace();
        let minutes = field(fields.next()?, 0, 59)?;
        let hours = field(fields.next()?, 0, 23)?;
        let dom = fields.next()?;
        let months = field(fields.next()?, 1, 12)?;
        let dow = fields.next()?;
        if fields.next().is_some() {
            return None;
        }
        let days = field(dom, 1, 31)?;
        let weekdays = field(dow, 0, 6)?;
        let either_day = !dom.starts_with('*') && !dow.starts_with('*');
        // Reject impossible dates before searching an entire calendar cycle.
        if !either_day
            && !(1..=12).any(|m| {
                let last = match m {
                    2 => 29,
                    4 | 6 | 9 | 11 => 30,
                    _ => 31,
                };
                months & (1 << m) != 0 && days & ((2u64 << last) - 1) != 0
            })
        {
            return None;
        }
        Some(Self {
            minutes,
            hours,
            days,
            months,
            weekdays,
            either_day,
        })
    }

    fn matches(&self, day: i64) -> bool {
        let Ok(date) = Date::from_julian_day(UNIX_DAY + day as i32) else {
            return false;
        };
        if self.months & (1 << (date.month() as u8)) == 0 {
            return false;
        }
        let dom = self.days & (1 << date.day()) != 0;
        let dow = self.weekdays & (1 << date.weekday().number_days_from_sunday()) != 0;
        if self.either_day {
            dom || dow
        } else {
            dom && dow
        }
    }

    // Search a half-open UTC interval with a single known offset. Such a
    // range covers at most two local dates. Skip directly to allowed minutes.
    fn segment(&self, start: i64, end: i64, offset: i64) -> Option<i64> {
        let local = start + offset;
        let mut day = local.div_euclid(DAY);
        while day * DAY < end + offset {
            let midnight = day * DAY;
            if self.matches(day) {
                let t = (local - midnight).max(0);
                for hour in t / 60..24 {
                    if self.hours & (1 << hour) == 0 {
                        continue;
                    }
                    let allowed = self.minutes & (u64::MAX << (t - hour * 60).max(0));
                    if allowed != 0 {
                        let candidate =
                            midnight + hour * 60 + allowed.trailing_zeros() as i64 - offset;
                        return (candidate < end).then_some(candidate);
                    }
                }
            }
            day += 1;
        }
        None
    }

    fn after(&self, first: i64, zone: &Zone) -> Option<i64> {
        let initial = first.div_euclid(DAY);
        // Gregorian dates and weekdays repeat after 400 years. A UTC day
        // intersects up to three candidate dates across all IANA offsets.
        for day in initial..initial + GREGORIAN_DAYS + 2 {
            if !self.matches(day) && !self.matches(day - 1) && !self.matches(day + 1) {
                continue;
            }
            let start = first.max(day * DAY);
            let end = (day + 1) * DAY;
            let before = zone.offset(start);
            let after = zone.offset(end - 1);
            let mut split = start;
            if before != after {
                // As in Paseo, IANA transitions are separated by over a day.
                // Locate the first real minute after this offset change.
                let mut high = end - 1;
                while split < high {
                    let mid = split + (high - split) / 2;
                    if zone.offset(mid) == before {
                        split = mid + 1
                    } else {
                        high = mid
                    }
                }
                if let Some(found) = self.segment(start, split, before) {
                    return Some(found);
                }
            }
            if let Some(found) = self.segment(split, end, after) {
                return Some(found);
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn utc(year: i32, month: u8, day: u8, hour: u8, minute: u8) -> i64 {
        Date::from_calendar_date(year, month.try_into().unwrap(), day)
            .unwrap()
            .with_hms(hour, minute, 0)
            .unwrap()
            .assume_utc()
            .unix_timestamp()
            * 1000
    }

    fn cron(expr: &str, zone: &str, after: i64) -> i64 {
        next(
            &json!({"type":"cron","expression":expr,"timezone":zone}),
            after,
        )
        .unwrap()
    }

    #[test]
    fn interval_and_strict_boundaries() {
        for interval in [60_000, 61_751, 172_800_000] {
            assert_eq!(
                next(&json!({"type":"every","everyMs":interval}), 123).unwrap(),
                123 + interval
            );
        }
        let minute = json!({"type":"cron","expression":"* * * * *"});
        assert_eq!(next(&minute, -1).unwrap(), 0);
        assert_eq!(next(&minute, 0).unwrap(), 60_000);
        assert_eq!(next(&minute, 59_999).unwrap(), 60_000);
        assert_eq!(
            next(&json!({"type":"cron","expression":"0 0 * * *"}), 0).unwrap(),
            86_400_000
        );
        assert_eq!(next(&minute, i64::MAX).unwrap_err(), INVALID);
        assert_eq!(next(&minute, i64::MIN).unwrap_err(), INVALID);
    }

    #[test]
    fn field_sets_and_days() {
        let wed = utc(2025, 1, 1, 0, 0);
        assert_eq!(
            cron(" 1,05,15-58/7  0-23/2 * * * ", "UTC", wed + 15 * MINUTE),
            wed + 22 * MINUTE
        );
        assert_eq!(
            cron("*/15 * * * *", "UTC", wed + 59 * MINUTE),
            wed + 60 * MINUTE
        );
        // Two restricted day fields are OR. If either starts with *, both must match.
        assert_eq!(cron("0 0 13 * 5", "UTC", wed), utc(2025, 1, 3, 0, 0));
        assert_eq!(cron("0 0 */2 * 1", "UTC", wed), utc(2025, 1, 13, 0, 0));
        assert_eq!(cron("0 0 31 2 6", "UTC", wed), utc(2025, 2, 1, 0, 0));
        assert_eq!(
            cron("0 0 29 2 *", "UTC", utc(2096, 3, 1, 0, 0)),
            utc(2104, 2, 29, 0, 0)
        );
    }

    #[test]
    fn local_dates_and_midnight() {
        let wed = utc(2025, 1, 1, 0, 0);
        for zone in ["Asia/Shanghai", "asia/shanghai", "+0800", "+08", "+08:00"] {
            assert_eq!(cron("0 0 2 1 *", zone, wed), utc(2025, 1, 1, 16, 0));
        }
        assert_eq!(
            cron("0 0 * * *", "Asia/Kathmandu", wed),
            utc(2025, 1, 1, 18, 15)
        );
        assert_eq!(cron("0 0 * * 3", "-03:30", wed), utc(2025, 1, 1, 3, 30));
        // Samoa skipped 30 December when it changed sides of the date line.
        assert_eq!(
            cron("0 0 30 * *", "Pacific/Apia", utc(2011, 12, 29, 10, 0)),
            utc(2012, 1, 29, 10, 0)
        );
    }

    #[test]
    fn dst_gaps_and_folds() {
        let ny = "America/New_York";
        assert_eq!(
            cron("30 2 * * *", ny, utc(2025, 3, 9, 6, 59)),
            utc(2025, 3, 10, 6, 30)
        );
        assert_eq!(
            cron("0 3 * * *", ny, utc(2025, 3, 9, 6, 59)),
            utc(2025, 3, 9, 7, 0)
        );
        let first = utc(2025, 11, 2, 5, 30);
        assert_eq!(cron("30 1 * * *", ny, first - 1), first);
        assert_eq!(cron("30 1 * * *", ny, first), utc(2025, 11, 2, 6, 30));
        // A fold need not be one hour long.
        assert_eq!(
            cron("45 1 * * *", "Australia/Lord_Howe", utc(2024, 4, 6, 14, 45)),
            utc(2024, 4, 6, 15, 15)
        );
    }

    #[test]
    fn invalid_cadences_and_zones() {
        for v in [
            json!(null),
            json!({}),
            json!({"type":"every","everyMs":59_999}),
            json!({"type":"every","everyMs":60_000.5}),
            json!({"type":"every","everyMs":i64::MAX}),
        ] {
            assert_eq!(next(&v, 1).unwrap_err(), INVALID);
        }
        for expression in [
            "",
            "1 2 3 4",
            "* * * * * *",
            "5/2 * * * *",
            "*/0 * * * *",
            "*/01 * * * *",
            "* 24 * * *",
            "60 * * * *",
            "*/99999999999999999999999 * * * *",
            "* * 0 * *",
            "* * * 13 *",
            "* * * * 7",
            "0 0 30 2 *",
            "0 0 31 4,6 *",
            "0 0 * * 3-1",
            "0 0 * * +3",
            "* * * * 3,,4",
            "0-10/2/3 * * * *",
            &"*".repeat(4096),
        ] {
            assert_eq!(
                next(&json!({"type":"cron","expression":expression}), 0).unwrap_err(),
                INVALID,
                "{expression}"
            );
        }
        for zone in [
            "Mars/Phobos",
            "../Etc/UTC",
            "/etc/localtime",
            "UTC+0100",
            "+24:00",
            "-11:66",
            "Asia//Shanghai",
            "a\0b",
        ] {
            assert_eq!(
                next(
                    &json!({"type":"cron","expression":"* * * * *","timezone":zone}),
                    0
                )
                .unwrap_err(),
                TIMEZONE,
                "{zone}"
            );
        }
    }
}
