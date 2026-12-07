// JSON with every object's keys sorted, as the iPad's JSONEncoder (.sortedKeys) writes it.
export function sortedJSON(value) {
  return JSON.stringify(value, (_, v) => {
    if (v && typeof v === "object" && !Array.isArray(v)) {
      return Object.fromEntries(Object.keys(v).sort().map((k) => [k, v[k]]));
    }
    return v;
  });
}

// The iPad's .iso8601 strategy keeps no fractional seconds and rejects dates that have them.
export function isoDate(date = new Date()) {
  return date.toISOString().replace(/\.\d{3}Z$/, "Z");
}
