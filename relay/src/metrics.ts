const MAX_LABEL = 64;

export function isExcluded(list: string | undefined, id: string | undefined): boolean {
  if (!list || !id) return false;
  const needle = id.trim().toLowerCase();
  if (!needle) return false;
  for (const part of list.split(/[\s,]+/)) {
    if (part.trim().toLowerCase() === needle) return true;
  }
  return false;
}

export function count(dataset: AnalyticsEngineDataset | undefined, event: string, labels: string[] = [], n: number | number[] = 1): void {
  if (!dataset) return;
  try {
    const doubles = Array.isArray(n) ? n : [n];
    dataset.writeDataPoint({ indexes: [event], blobs: [event, ...labels.map((label) => label.slice(0, MAX_LABEL))], doubles });
  } catch {
  }
}
