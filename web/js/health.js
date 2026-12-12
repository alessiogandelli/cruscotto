/* Derive an explicit health verdict from measured thresholds. No score. */

export function computeHealth(sample, info, errors = {}) {
  const reasons = [];
  let level = 0; // 0 nominal, 1 warning, 2 critical

  const add = (severity, text) => {
    reasons.push({ severity, text });
    level = Math.max(level, severity);
  };

  if (!sample) {
    return { level: 0, label: "Unknown", tone: "warn", reasons: [{ severity: 1, text: "Waiting for the first sample" }] };
  }

  const pressure = sample.pressure_level;
  if (pressure >= 2) add(2, "macOS memory pressure is critical");
  else if (pressure === 1) add(1, "macOS memory pressure is elevated");

  if (typeof sample.mem_pressure === "number") {
    if (sample.mem_pressure >= 92) add(2, `RAM at ${sample.mem_pressure.toFixed(1)}%`);
    else if (sample.mem_pressure >= 85) add(1, `RAM at ${sample.mem_pressure.toFixed(1)}%`);
  }

  if (typeof sample.cpu_temp === "number") {
    if (sample.cpu_temp >= 95) add(2, `CPU at ${sample.cpu_temp.toFixed(0)} °C`);
    else if (sample.cpu_temp >= 85) add(1, `CPU at ${sample.cpu_temp.toFixed(0)} °C`);
  }

  if (typeof sample.cpu_busy === "number") {
    if (sample.cpu_busy >= 95) add(1, `CPU busy at ${sample.cpu_busy.toFixed(0)}%`);
    else if (sample.cpu_busy >= 90) add(1, `CPU busy at ${sample.cpu_busy.toFixed(0)}%`);
  }

  if (sample.disk_total && typeof sample.disk_free === "number") {
    const freePct = (sample.disk_free / sample.disk_total) * 100;
    if (freePct < 5) add(2, `Disk only ${freePct.toFixed(1)}% free`);
    else if (freePct < 10) add(1, `Disk only ${freePct.toFixed(1)}% free`);
  }

  if (sample.swap_total && typeof sample.swap_used === "number") {
    const usedPct = (sample.swap_used / sample.swap_total) * 100;
    if (usedPct >= 90) add(1, `Swap at ${usedPct.toFixed(0)}%`);
  }

  const problemCount = Object.keys(errors || {}).filter((key) => key !== "collector").length;
  if (problemCount) add(1, `${problemCount} metric${problemCount > 1 ? "s" : ""} unavailable`);

  if (!reasons.length) {
    reasons.push({ severity: 0, text: "All measured resources within nominal range" });
    if (!sample.macmon && info && !info.macmon) {
      reasons.push({ severity: 1, text: "macmon is not installed: sensors unavailable" });
    }
  }

  const label = level >= 2 ? "Critical" : level >= 1 ? "Attention" : "Nominal";
  return {
    level,
    label,
    tone: level >= 2 ? "crit" : level >= 1 ? "warn" : "ok",
    reasons,
  };
}
