export function roomObjectName(room: string): string {
  return `v2:${room}`;
}

export const moveRoomPath = "/v1/internal/move-room";

export const moveRoomsUntil = Date.UTC(2026, 11, 31);

const northeastAsia = new Set(["KR", "JP", "TW", "HK", "MO", "CN", "MN"]);
const southeastAsia = new Set(["SG", "MY", "ID", "TH", "VN", "PH", "KH", "LA", "MM", "BN", "TL"]);
const middleEast = new Set(["AE", "SA", "QA", "BH", "KW", "OM", "IL", "JO", "LB", "IQ", "IR", "YE", "SY", "TR"]);

export function roomLocation(country?: string, continent?: string): DurableObjectLocationHint | undefined {
  if (!country) return undefined;
  if (northeastAsia.has(country)) return "apac-ne";
  if (southeastAsia.has(country)) return "apac-se";
  if (middleEast.has(country)) return "me";
  switch (continent) {
    case "AS":
      return "apac";
    case "OC":
      return "oc";
    case "SA":
      return "sam";
    case "AF":
      return "afr";
    default:
      return undefined;
  }
}
