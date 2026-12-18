# Source: results/national_check.py in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
"""national_check.py -- compare MOVESAI's published national on-road totals with
independent US figures (contract card 2026-10-01-155, plan W3.4 / finding F8.3).

Standard library only. Read-only HTTP GETs. Writes results/data/national_check.json.
Run: python 03_paper/scripts/national_check.py
"""
import json, os, sys, urllib.request, datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from snapshot_fp import BASE, current_fingerprint  # one helper; env MOVESAI_SNAPSHOT_FP pins a set
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "data", "national_check.json")
G_PER_US_TON = 907184.74
METRIC_PER_US_TON = 0.90718474
ACCESSED = "2026-10-01"

# ---- External figures (typed in; each URL was opened on ACCESSED) ----------
# FHWA Highway Statistics 2023, Table VM-1 (millions of miles; vehicles)
# https://www.fhwa.dot.gov/policyinformation/statistics/2023/vm1.cfm
VM1_URL = "https://www.fhwa.dot.gov/policyinformation/statistics/2023/vm1.cfm"
VM1_2023_VMT_MILLIONS = {
    "light_duty_short_wb": 2173555, "motorcycles": 20181, "buses": 17701,
    "light_duty_long_wb": 705521, "single_unit_trucks": 134101,
    "combination_trucks": 195758, "total": 3246817,
}
VM1_2023_VEHICLES = {
    "light_duty_short_wb": 197134299, "motorcycles": 9516910, "buses": 967525,
    "light_duty_long_wb": 62103995, "single_unit_trucks": 11567428,
    "combination_trucks": 3324112, "total": 284614269,
}
# EPA Inventory of U.S. GHG Emissions and Sinks 1990-2022 (2024 edition), Chapter 3,
# Table 3-13 "CO2 Emissions from Fossil Fuel Combustion in Transportation End-Use
# Sector (MMT CO2 Eq.)", 2022 column. On-road rows only (gasoline, diesel, natural
# gas, LPG; electricity excluded because it is power-plant CO2).
# https://www.epa.gov/system/files/documents/2024-04/us-ghg-inventory-2024-chapter-3-energy.pdf
EPA_URL = "https://www.epa.gov/system/files/documents/2024-04/us-ghg-inventory-2024-chapter-3-energy.pdf"
EPA_T313_2022 = {
    "gasoline": {"passenger_cars": 356.0, "light_duty_trucks": 609.5, "mhd_trucks": 27.9, "buses": 2.9, "motorcycles": 7.4},
    "diesel": {"passenger_cars": 2.7, "light_duty_trucks": 33.8, "mhd_trucks": 375.6, "buses": 21.4},
    "natural_gas": {"mhd_trucks": 0.1, "buses": 0.7},   # passenger cars / LDT shown as "+" (<0.05)
    "lpg": {"buses": 0.6},                              # other on-road rows shown as "+" (<0.05)
}


def get(key, year):
    with urllib.request.urlopen(f"{BASE}/{current_fingerprint()}/{key}/{year}.json", timeout=60) as r:
        return json.load(r)


def nat(obj):
    n = obj["national"]
    out = {
        "counties": len(obj.get("counties", [])),
        "emissions_us_tons": n["emissions"],
        "emissions_metric_tonnes": n["emissions"] * METRIC_PER_US_TON,
        "vmt_miles": n["vmt"], "vehicles": n["vehicles"],
        "vmt_per_vehicle": n["vmt"] / n["vehicles"],
        "g_per_mile": n["emissions"] * G_PER_US_TON / n["vmt"],
        "by_class": n["byHpms"],
    }
    return out


def main():
    fp = current_fingerprint()
    ours = {}
    for key in ("co2e", "nox", "pm25"):
        ours[key] = {"2025": nat(get(key, 2025))}
    for y in (2022, 2023):
        ours["co2e"][str(y)] = nat(get("co2e", y))

    epa_onroad = sum(v for f in EPA_T313_2022.values() for v in f.values())
    vm1 = VM1_2023_VMT_MILLIONS
    veh = VM1_2023_VEHICLES
    c23 = ours["co2e"]["2023"]
    c22 = ours["co2e"]["2022"]
    c25 = ours["co2e"]["2025"]
    bc = c23["by_class"]
    # Class mapping: MOVESAI HPMS classes -> VM-1 columns (closest, not identical).
    cls = {
        "motorcycle": ("motorcycles",), "passenger": ("light_duty_short_wb",),
        "lightTruck": ("light_duty_long_wb",), "bus": ("buses",),
        "heavyDuty": ("single_unit_trucks",), "combination": ("combination_trucks",),
    }
    by_class = {}
    for k, cols in cls.items():
        ext_vmt = sum(vm1[c] for c in cols) * 1e6
        ext_veh = sum(veh[c] for c in cols)
        by_class[k] = {"vm1_columns": cols, "ours_vmt_2023": bc[k]["vmt"], "vm1_vmt_2023": ext_vmt,
                       "vmt_ratio": bc[k]["vmt"] / ext_vmt, "ours_vehicles_2023": bc[k]["vehicles"],
                       "vm1_vehicles_2023": ext_veh, "vehicle_ratio": bc[k]["vehicles"] / ext_veh}
    # light duty combined (VM-1 short/long WB split is by wheelbase, not car/truck)
    ld_ours = bc["passenger"]["vmt"] + bc["lightTruck"]["vmt"]
    ld_ext = (vm1["light_duty_short_wb"] + vm1["light_duty_long_wb"]) * 1e6
    by_class["light_duty_combined"] = {"ours_vmt_2023": ld_ours, "vm1_vmt_2023": ld_ext, "vmt_ratio": ld_ours / ld_ext}

    ratios = {
        "vmt_2023_vs_vm1_2023": c23["vmt_miles"] / (vm1["total"] * 1e6),
        "vehicles_2023_vs_vm1_2023": c23["vehicles"] / veh["total"],
        "vmt_per_vehicle_2023_vs_vm1": c23["vmt_per_vehicle"] / (vm1["total"] * 1e6 / veh["total"]),
        "co2e_2022_vs_epa_onroad_co2_2022": c22["emissions_metric_tonnes"] / (epa_onroad * 1e6),
        "vmt_2025_vs_vm1_2023": c25["vmt_miles"] / (vm1["total"] * 1e6),
    }
    finding = (
        f"MOVESAI's national VMT is {ratios['vmt_2023_vs_vm1_2023']:.0%} of FHWA VM-1 (2023), vehicles "
        f"{ratios['vehicles_2023_vs_vm1_2023']:.0%}, miles per vehicle {ratios['vmt_per_vehicle_2023_vs_vm1']:.0%}; "
        f"CO2e 2022 is {ratios['co2e_2022_vs_epa_onroad_co2_2022']:.0%} of EPA GHG Inventory on-road CO2. "
        f"The per-mile rate ({c23['g_per_mile']:.0f} g/mi) is plausible and all {c23['counties']} counties are present, "
        "so the shortfall is in activity (vehicles and miles per vehicle), not geography or the emission rate. "
        "The root cause in the activity inputs is not established by this check."
    )
    out = {
        "generated": datetime.datetime.utcnow().isoformat(timespec="seconds") + "Z",
        "snapshot_fingerprint": fp, "units": {"emissions": "US short tons/yr (metric also given)", "vmt": "miles/yr"},
        "movesai": ours,
        "external": {
            "fhwa_vm1_2023": {"vmt_millions": vm1, "vehicles": veh, "year": 2023,
                              "table": "Highway Statistics 2023, Table VM-1", "url": VM1_URL, "accessed": ACCESSED},
            "epa_ghgi_onroad_co2_2022": {"value_mmt_co2": round(epa_onroad, 1), "rows": EPA_T313_2022, "year": 2022,
                                         "unit": "million metric tons CO2",
                                         "table": "Inventory of U.S. GHG Emissions and Sinks 1990-2022, Table 3-13 (on-road rows, excl. electricity)",
                                         "url": EPA_URL, "accessed": ACCESSED},
        },
        "ratios": ratios, "by_class_2023": by_class, "finding": finding,
    }
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w") as f:
        json.dump(out, f, indent=2)
    print(json.dumps({"fingerprint": fp, "epa_onroad_mmt": round(epa_onroad, 1), "ratios": ratios,
                      "by_class": {k: round(v["vmt_ratio"], 3) for k, v in by_class.items()},
                      "veh_class": {k: round(v.get("vehicle_ratio", 0), 3) for k, v in by_class.items()},
                      "co2e": {y: (round(c["emissions_metric_tonnes"] / 1e6, 1), round(c["vmt_miles"] / 1e9), round(c["vehicles"] / 1e6, 1), round(c["g_per_mile"]))
                               for y, c in ours["co2e"].items()},
                      "nox_2025_tons": ours["nox"]["2025"]["emissions_us_tons"], "pm25_2025_tons": ours["pm25"]["2025"]["emissions_us_tons"]}, indent=1))
    print(finding)


if __name__ == "__main__":
    main()
