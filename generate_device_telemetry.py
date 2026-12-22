"""
Generates the device-telemetry feed: the first-party signal a device-resident ad
network actually owns.

Why this exists
---------------
Every other feed in this project describes what happened *inside the ad system* --
a request, an auction, an impression, a conversion. None of it describes the
device the ad was served on. On a network whose inventory is the device itself,
that is the asset: what kind of machine it is, and what the person does on it.

Two tables are produced, both keyed to the device population that
generate_ads_events.py already created, so the two halves join on device_id
rather than on a synthetic key invented here:

  device_profiles          one row per device: hardware class, OS, market, and
                           the telemetry consent flag.
  device_telemetry_daily   device x day x app category: foreground minutes and
                           session count.

Consent is modelled, not assumed
--------------------------------
A fixed share of devices have telemetry_consent = false. Those devices still
appear in the profile table -- they exist, they are sold ads, they are simply
not eligible for behavioural segmentation. Dropping them at generation time
would make the downstream consent gate untestable, which is the opposite of
what a governance control is for. The gate lives in the models and is asserted
by tests/assert_no_unconsented_devices_in_segments.sql.

Deterministic: same seed, same bytes.
"""

import argparse
import csv
import gzip
import json
import os
from datetime import datetime, timedelta, timezone

import numpy as np

ADS_DIR = "data/ads"
OUT_DIR = "data/device"
TS_FMT = "%Y-%m-%d %H:%M:%S"

# Share of devices whose owner has not consented to telemetry collection. These
# devices are ad-eligible and segmentation-ineligible, which is the distinction
# the whole audience layer has to respect.
CONSENT_RATE = 0.82

# Hardware mix. Weights are a plausible consumer-PC fleet, not a measured one.
FORM_FACTORS = ["laptop", "desktop", "tablet"]
FORM_FACTOR_WEIGHTS = [0.68, 0.24, 0.08]

MODEL_FAMILIES = {
    "laptop": ["pavilion", "envy", "spectre", "omen", "elitebook"],
    "desktop": ["pavilion_desktop", "envy_desktop", "omen_desktop", "elitedesk"],
    "tablet": ["tablet_x2", "tablet_go"],
}

# Premium families get more memory and a better display, which is what makes a
# hardware-based segment ("premium creative machines") mean something.
PREMIUM = {"spectre", "omen", "elitebook", "omen_desktop", "elitedesk", "envy"}

OS_BUILDS = ["11.23H2", "11.24H2", "11.25H1", "10.22H2"]
OS_WEIGHTS = [0.22, 0.38, 0.28, 0.12]

COUNTRIES = ["US", "CA", "GB", "DE", "FR", "IN", "BR", "AU"]
COUNTRY_WEIGHTS = [0.44, 0.08, 0.10, 0.09, 0.07, 0.10, 0.07, 0.05]

APP_CATEGORIES = [
    "video",
    "gaming",
    "productivity",
    "creative",
    "shopping",
    "education",
    "browsing",
]

# Each device is assigned a persona, and the persona sets the shape of its daily
# minutes per category. Without personas every device looks the same once the
# noise is averaged out, and a segment built on the result is meaningless.
PERSONAS = {
    "streamer":     {"video": 95, "browsing": 35, "shopping": 12, "gaming": 10, "productivity": 8,  "creative": 3,  "education": 3},
    "gamer":        {"gaming": 120, "video": 35, "browsing": 20, "shopping": 6,  "productivity": 6,  "creative": 4,  "education": 2},
    "professional": {"productivity": 150, "browsing": 40, "video": 20, "shopping": 8, "creative": 10, "education": 6, "gaming": 4},
    "creator":      {"creative": 130, "productivity": 45, "video": 40, "browsing": 25, "shopping": 8, "gaming": 6, "education": 5},
    "student":      {"education": 85, "video": 50, "browsing": 35, "gaming": 25, "productivity": 25, "shopping": 8, "creative": 10},
    "casual":       {"browsing": 45, "video": 30, "shopping": 15, "productivity": 12, "gaming": 10, "education": 5, "creative": 3},
}
PERSONA_NAMES = list(PERSONAS)
PERSONA_WEIGHTS = [0.20, 0.16, 0.24, 0.10, 0.12, 0.18]


def read_devices():
    """Device ids and first/last seen, taken from the ad feed rather than invented."""
    path = os.path.join(ADS_DIR, "ads_device_identities")
    if not os.path.isdir(path):
        raise SystemExit(
            "data/ads/ads_device_identities not found. "
            "Run generate_ads_events.py first -- this feed is keyed to its device population."
        )
    rows = []
    for name in sorted(os.listdir(path)):
        if not name.endswith(".csv.gz"):
            continue
        with gzip.open(os.path.join(path, name), "rt", newline="") as fh:
            for r in csv.DictReader(fh):
                rows.append((r["device_id"], r["platform"], r["first_seen_ts"], r["last_seen_ts"]))
    if not rows:
        raise SystemExit("device identity feed is empty")
    return rows


def write_gz(table, header, rows):
    out = os.path.join(OUT_DIR, table)
    os.makedirs(out, exist_ok=True)
    with gzip.open(os.path.join(out, "part-0000.csv.gz"), "wt", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(header)
        w.writerows(rows)
    return len(rows)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument(
        "--days",
        type=int,
        default=28,
        help="Telemetry window, counted back from the ad feed's last day. "
             "28 matches the trailing window the affinity model uses.",
    )
    args = ap.parse_args()

    rng = np.random.default_rng(args.seed)
    devices = read_devices()
    os.makedirs(OUT_DIR, exist_ok=True)

    last_seen = max(datetime.strptime(d[3], TS_FMT) for d in devices)
    window_end = last_seen.date()
    window_start = window_end - timedelta(days=args.days - 1)

    profiles = []
    daily = []

    n = len(devices)
    form_factors = rng.choice(FORM_FACTORS, size=n, p=FORM_FACTOR_WEIGHTS)
    personas = rng.choice(PERSONA_NAMES, size=n, p=PERSONA_WEIGHTS)
    os_builds = rng.choice(OS_BUILDS, size=n, p=OS_WEIGHTS)
    countries = rng.choice(COUNTRIES, size=n, p=COUNTRY_WEIGHTS)
    consents = rng.random(n) < CONSENT_RATE
    # Activity level varies by an order of magnitude across a real fleet; a flat
    # rate would make every device in a persona qualify for the same segments.
    intensity = rng.lognormal(mean=0.0, sigma=0.45, size=n)

    for i, (device_id, platform, first_seen, _last) in enumerate(devices):
        ff = str(form_factors[i])
        family = str(rng.choice(MODEL_FAMILIES[ff]))
        is_premium = family in PREMIUM
        memory_gb = int(rng.choice([16, 32], p=[0.6, 0.4]) if is_premium else rng.choice([8, 16], p=[0.65, 0.35]))
        persona = str(personas[i])
        consent = bool(consents[i])

        profiles.append([
            device_id,
            ff,
            family,
            "premium" if is_premium else "mainstream",
            memory_gb,
            "qhd_plus" if is_premium else "fhd",
            str(os_builds[i]),
            str(countries[i]),
            persona,
            str(consent).lower(),
            first_seen,
        ])

        # Telemetry rows exist only for consented devices. A non-consented device
        # with zero rows is indistinguishable from a consented device that was
        # switched off, which is why the consent flag on the profile is the gate
        # rather than the absence of rows.
        if not consent:
            continue

        base = PERSONAS[persona]
        active_days = int(min(args.days, max(3, rng.normal(args.days * 0.62, 4))))
        day_offsets = rng.choice(args.days, size=active_days, replace=False)
        for off in sorted(day_offsets):
            day = window_start + timedelta(days=int(off))
            for category, mean_minutes in base.items():
                if mean_minutes < 5 and rng.random() < 0.5:
                    continue
                minutes = float(rng.gamma(2.0, (mean_minutes * intensity[i]) / 2.0 / args.days * 7))
                if minutes < 0.5:
                    continue
                sessions = int(max(1, round(minutes / rng.uniform(8, 25))))
                daily.append([device_id, day.isoformat(), category, round(minutes, 2), sessions])

    counts = {
        "device_profiles": write_gz(
            "device_profiles",
            ["device_id", "form_factor", "model_family", "tier", "memory_gb", "display_class",
             "os_build", "country", "usage_persona", "telemetry_consent", "enrolled_ts"],
            profiles,
        ),
        "device_telemetry_daily": write_gz(
            "device_telemetry_daily",
            ["device_id", "activity_date", "app_category", "foreground_minutes", "session_count"],
            daily,
        ),
    }

    manifest = {
        "generated_at_utc": datetime.now(timezone.utc).strftime(TS_FMT),
        "seed": args.seed,
        "window_start": str(window_start),
        "window_end": str(window_end),
        "telemetry_days": args.days,
        "consent_rate_target": CONSENT_RATE,
        "consented_devices": int(sum(1 for p in profiles if p[9] == "true")),
        "total_devices": len(profiles),
        "app_categories": APP_CATEGORIES,
        "row_counts": counts,
        "total_rows": int(sum(counts.values())),
    }
    with open(os.path.join(OUT_DIR, "_manifest.json"), "w") as fh:
        json.dump(manifest, fh, indent=2)

    print()
    for name, c in counts.items():
        print(f"  {name:<24} {c:>12,} rows")
    print(f"\n  consented {manifest['consented_devices']:,} of {manifest['total_devices']:,} devices")
    print(f"  total {manifest['total_rows']:,} rows -> {OUT_DIR}")


if __name__ == "__main__":
    main()
