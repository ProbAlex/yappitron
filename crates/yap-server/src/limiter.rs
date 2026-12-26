//! In-memory fixed-window rate limiter. Counters live in RAM only and vanish on restart, so
//! no IP address or username is ever persisted for rate limiting.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// Hard cap on tracked buckets so an attacker spraying unique keys can never exhaust RAM or
/// stall the mutex with unbounded scans.
pub const MAX_ENTRIES: usize = 50_000;

struct Bucket {
    start: Instant,
    window: Duration,
    hits: u32,
    max: u32,
}

impl Bucket {
    fn is_saturated(&self) -> bool {
        self.hits >= self.max
    }
}

pub struct RateLimiter {
    max_entries: usize,
    windows: Mutex<HashMap<String, Bucket>>,
}

impl Default for RateLimiter {
    fn default() -> Self {
        Self::with_capacity(MAX_ENTRIES)
    }
}

impl RateLimiter {
    pub fn with_capacity(max_entries: usize) -> Self {
        Self {
            max_entries: max_entries.max(1),
            windows: Mutex::new(HashMap::new()),
        }
    }

    pub fn len(&self) -> usize {
        self.windows.lock().unwrap().len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Count one hit for `key`. Returns `false` once more than `max` hits land in `window`.
    pub fn allow(&self, key: &str, max: u32, window: Duration) -> bool {
        self.allow_at(key, max, window, Instant::now())
    }

    fn allow_at(&self, key: &str, max: u32, window: Duration, now: Instant) -> bool {
        let mut map = self.windows.lock().unwrap();
        if let Some(entry) = map.get_mut(key) {
            if now.duration_since(entry.start) >= window {
                entry.start = now;
                entry.window = window;
                entry.hits = 0;
            }
            entry.max = max;
            entry.hits = entry.hits.saturating_add(1);
            return entry.hits <= max;
        }

        if map.len() >= self.max_entries {
            // Sweep expired entries first.
            map.retain(|_, b| now.duration_since(b.start) < b.window);
            // If still at capacity, evict exactly `evict_count` (~25%) in O(n) average time so
            // subsequent inserts stay O(1) without rescanning on every call. Prefer evicting
            // non-saturated buckets (`hits < max`) before saturated ones, oldest first within
            // each tier, and bound removal strictly to `evict_count` even when timestamps tie.
            if map.len() >= self.max_entries {
                let target = (self.max_entries * 3 / 4).min(self.max_entries - 1);
                let evict_count = map.len() - target;
                let mut ranks: Vec<(bool, Instant)> =
                    map.values().map(|b| (b.is_saturated(), b.start)).collect();
                let (_, cutoff, _) = ranks.select_nth_unstable(evict_count - 1);
                let cutoff = *cutoff;
                // Strictly smaller entries are always <= evict_count - 1.
                map.retain(|_, b| (b.is_saturated(), b.start) >= cutoff);
                let mut remaining = map.len().saturating_sub(target);
                if remaining > 0 {
                    map.retain(|_, b| {
                        if remaining > 0 && (b.is_saturated(), b.start) == cutoff {
                            remaining -= 1;
                            false
                        } else {
                            true
                        }
                    });
                }
            }
        }

        map.insert(
            key.to_string(),
            Bucket {
                start: now,
                window,
                hits: 1,
                max,
            },
        );
        1 <= max
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blocks_after_max_and_resets() {
        let l = RateLimiter::default();
        let w = Duration::from_millis(50);
        assert!(l.allow("k", 2, w));
        assert!(l.allow("k", 2, w));
        assert!(!l.allow("k", 2, w));
        assert!(l.allow("other", 2, w));
        std::thread::sleep(Duration::from_millis(60));
        assert!(l.allow("k", 2, w));
    }

    #[test]
    fn capacity_is_strictly_bounded_under_key_flood() {
        let l = RateLimiter::with_capacity(100);
        let w = Duration::from_secs(3600);
        for i in 0..1_000 {
            assert!(l.allow(&format!("flood-{i}"), 5, w));
            assert!(
                l.len() <= 100,
                "len {} exceeded cap 100 at iteration {i}",
                l.len()
            );
        }
        assert!(l.len() <= 100);
        // The most recent key is still tracked and rate-limited.
        for _ in 1..5 {
            assert!(l.allow("flood-999", 5, w));
        }
        assert!(!l.allow("flood-999", 5, w));
    }

    #[test]
    fn expired_entries_are_swept_before_evicting_active_ones() {
        let l = RateLimiter::with_capacity(4);
        let short = Duration::from_millis(20);
        let long = Duration::from_secs(3600);
        assert!(l.allow("active", 1, long));
        assert!(l.allow("exp-1", 5, short));
        assert!(l.allow("exp-2", 5, short));
        assert!(l.allow("exp-3", 5, short));
        std::thread::sleep(Duration::from_millis(30));
        assert!(l.allow("fresh", 5, long));
        // Expired entries were swept, so "active" survived and is still rate-limited.
        assert!(!l.allow("active", 1, long));
        assert_eq!(l.len(), 2);
    }

    #[test]
    fn tied_timestamps_evict_only_25_percent_and_preserve_saturated_buckets() {
        let l = RateLimiter::with_capacity(100);
        let w = Duration::from_secs(3600);
        let t0 = Instant::now();

        // Fill 10 saturated buckets (at limit) and 90 non-saturated buckets all at the exact same
        // Instant `t0`.
        for i in 0..10 {
            let k = format!("sat-{i}");
            assert!(l.allow_at(&k, 2, w, t0));
            assert!(l.allow_at(&k, 2, w, t0));
            assert!(!l.allow_at(&k, 2, w, t0));
        }
        for i in 0..90 {
            assert!(l.allow_at(&format!("cool-{i}"), 10, w, t0));
        }
        assert_eq!(l.len(), 100);

        // Trigger eviction with one more insert at the same `t0`.
        assert!(l.allow_at("trigger", 10, w, t0));
        // Exactly 25 evicted (100 -> 75) + 1 inserted = 76; never wipes the map on tied Instants!
        assert_eq!(l.len(), 76);

        // Every saturated bucket survived because non-saturated buckets were evicted first.
        for i in 0..10 {
            assert!(
                !l.allow_at(&format!("sat-{i}"), 2, w, t0),
                "saturated bucket sat-{i} must not be evicted before non-saturated ones"
            );
        }
    }
}
