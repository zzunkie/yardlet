import { afterEach, describe, expect, it, vi } from "vitest";
import edge, { isBot, isSiteBot, normalizeSitePath, sanitizeSitePath, sanitizeSource, visitSource, yardletVersion, type EdgeEnv } from "../src/index";

const RELEASES = "https://github.com/zzunkie/yardlet/releases/download";
const SPARKLE = "Yardlet/0.11.16 Sparkle/2.10.1";
const SAFARI = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15";

function appcast(version: string, suffix = ""): string {
  return `<?xml version="1.0"?><rss><channel><item><title>${version}</title>
    <enclosure url="${RELEASES}/v${version}/Yardlet-${version}${suffix}.dmg" length="1" type="application/octet-stream"/>
  </item></channel></rss>`;
}

function fakeSite(feeds: Record<string, string> = { "/appcast.xml": appcast("0.11.16"), "/appcast-x86_64.xml": appcast("0.11.16", "-x86_64") }) {
  return vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    const request = new Request(input, init);
    const body = feeds[new URL(request.url).pathname];
    return body ? new Response(body, { headers: { "content-type": "application/xml", etag: '"feed"' } }) : new Response("missing", { status: 404 });
  });
}

function metrics() {
  const points: AnalyticsEngineDataPoint[] = [];
  return { points, dataset: { writeDataPoint: (point?: AnalyticsEngineDataPoint) => void points.push(point!) } };
}

function call(env: EdgeEnv, url: string, init: RequestInit = {}): Promise<Response> {
  return edge.fetch(new Request(url, init) as Request<unknown, IncomingRequestCfProperties>, env);
}

afterEach(() => {
  vi.restoreAllMocks();
});

describe("user agents", () => {
  it("reads Yardlet's version from Sparkle's user agent", () => {
    expect(yardletVersion(SPARKLE)).toBe("0.11.16");
    expect(yardletVersion("Yardlet/1.0 Sparkle/2.10.1")).toBe("1.0");
    expect(yardletVersion("Yardlet/<script> Sparkle/2.10.1")).toBe("other");
    expect(yardletVersion(SAFARI)).toBeNull();
    expect(yardletVersion("yardlet-edge")).toBeNull();
    expect(yardletVersion(null)).toBeNull();
  });

  it("tells crawlers and previews from people and Homebrew", () => {
    for (const agent of [null, "", "Googlebot/2.1 (+http://www.google.com/bot.html)", "Slackbot-LinkExpanding 1.0", "facebookexternalhit/1.1", "python-requests/2.32"]) {
      expect(isBot(agent)).toBe(true);
    }
    for (const agent of [SAFARI, "Homebrew/4.6.0 (Macintosh; arm64 Mac OS X 26.1) curl/8.7.1", "curl/8.7.1"]) {
      expect(isBot(agent)).toBe(false);
    }
  });
});

describe("appcast", () => {
  it("passes the appcast on unchanged and counts a check by version and architecture", async () => {
    const site = fakeSite();
    const { points, dataset } = metrics();
    const response = await call({ METRICS: dataset }, "https://yardlet.app/appcast-x86_64.xml", { headers: { "user-agent": SPARKLE } });
    expect(response.status).toBe(200);
    expect(response.headers.get("etag")).toBe('"feed"');
    expect(await response.text()).toBe(appcast("0.11.16", "-x86_64"));
    expect(new Request(site.mock.calls[0][0]).url).toBe("https://yardlet.app/appcast-x86_64.xml");
    expect(points).toEqual([{ indexes: ["update.check"], blobs: ["update.check", "0.11.16", "x86_64"], doubles: [1] }]);
  });

  it("counts nothing for a browser, a HEAD request or a missing dataset", async () => {
    fakeSite();
    const { points, dataset } = metrics();
    await call({ METRICS: dataset }, "https://yardlet.app/appcast.xml", { headers: { "user-agent": SAFARI } });
    await call({ METRICS: dataset }, "https://yardlet.app/appcast.xml", { method: "HEAD", headers: { "user-agent": SPARKLE } });
    expect(points).toEqual([]);
    expect((await call({}, "https://yardlet.app/appcast.xml", { headers: { "user-agent": SPARKLE } })).status).toBe(200);
  });
});

describe("downloads", () => {
  it("redirects to the newest image for the architecture and counts the channel", async () => {
    fakeSite();
    const { points, dataset } = metrics();
    const env = { METRICS: dataset, RELEASES, FEED_ORIGIN: "https://yardlet.app" };
    const arm = await call(env, "https://dl.yardlet.app/site/arm64", { headers: { "user-agent": SAFARI } });
    expect(arm.status).toBe(302);
    expect(arm.headers.get("location")).toBe(`${RELEASES}/v0.11.16/Yardlet-0.11.16.dmg`);
    const intel = await call(env, "https://dl.yardlet.app/somewhere/x86_64", { headers: { "user-agent": SAFARI } });
    expect(intel.headers.get("location")).toBe(`${RELEASES}/v0.11.16/Yardlet-0.11.16-x86_64.dmg`);
    expect(points.map((point) => point.blobs)).toEqual([
      ["download", "site", "arm64", "latest", "direct", ""],
      ["download", "other", "x86_64", "latest", "direct", ""],
    ]);
  });

  it("records coarse download attribution from query parameters or referer without forwarding them", async () => {
    fakeSite();
    const { points, dataset } = metrics();
    const env = { METRICS: dataset, RELEASES, FEED_ORIGIN: "https://yardlet.app" };
    const fromSite = await call(env, "https://dl.yardlet.app/site/arm64?src=old.reddit.com&land=/blog/code-mode.html", {
      headers: { "user-agent": SAFARI, referer: "https://yardlet.app/ko/" },
    });
    expect(fromSite.headers.get("location")).toBe(`${RELEASES}/v0.11.16/Yardlet-0.11.16.dmg`);
    const fromRef = await call(env, "https://dl.yardlet.app/site/x86_64", {
      headers: { "user-agent": SAFARI, referer: "https://yardlet.app/blog/what-is-code-mode.html" },
    });
    expect(fromRef.headers.get("location")).toBe(`${RELEASES}/v0.11.16/Yardlet-0.11.16-x86_64.dmg`);
    expect(points.map((point) => point.blobs)).toEqual([
      ["download", "site", "arm64", "latest", "reddit.com", "/blog/code-mode.html"],
      ["download", "site", "x86_64", "latest", "site", "/blog/what-is-code-mode.html"],
    ]);
  });

  it("redirects a pinned version without reading the appcast", async () => {
    const site = fakeSite();
    const { points, dataset } = metrics();
    const response = await call({ METRICS: dataset }, "https://dl.yardlet.app/homebrew/x86_64/0.11.15", {
      headers: { "user-agent": "Homebrew/4.6.0 curl/8.7.1" },
    });
    expect(response.headers.get("location")).toBe(`${RELEASES}/v0.11.15/Yardlet-0.11.15-x86_64.dmg`);
    expect(site).not.toHaveBeenCalled();
    expect(points.map((point) => point.blobs)).toEqual([["download", "homebrew", "x86_64", "pinned", "direct", ""]]);
  });

  it("still redirects crawlers and HEAD requests but does not count them", async () => {
    fakeSite();
    const { points, dataset } = metrics();
    expect((await call({ METRICS: dataset }, "https://dl.yardlet.app/site/arm64", { headers: { "user-agent": "Googlebot/2.1" } })).status).toBe(302);
    expect((await call({ METRICS: dataset }, "https://dl.yardlet.app/site/arm64", { method: "HEAD", headers: { "user-agent": SAFARI } })).status).toBe(302);
    expect(points).toEqual([]);
  });

  it("falls back to the latest release when the appcast offers no image from the releases", async () => {
    fakeSite({ "/appcast.xml": appcast("0.11.16").replace(RELEASES, "https://elsewhere.example.test") });
    const response = await call({}, "https://dl.yardlet.app/site/arm64", { headers: { "user-agent": SAFARI } });
    expect(response.headers.get("location")).toBe("https://github.com/zzunkie/yardlet/releases/latest");
    const missing = await call({}, "https://dl.yardlet.app/site/x86_64", { headers: { "user-agent": SAFARI } });
    expect(missing.headers.get("location")).toBe("https://github.com/zzunkie/yardlet/releases/latest");
  });

  it("falls back for an enclosure that steps out of the releases or carries a query", async () => {
    for (const url of [
      `${RELEASES}/../../other/releases/download/v1.0.0/Yardlet-1.0.0.dmg`,
      `${RELEASES}/v0.11.16/Yardlet-0.11.16.dmg?x=1.dmg`,
      `${RELEASES}/v0.11.16/Yardlet-0.11.16.dmg#.dmg`,
    ]) {
      vi.restoreAllMocks();
      fakeSite({ "/appcast.xml": `<rss><channel><item><enclosure url="${url}" length="1"/></item></channel></rss>` });
      const response = await call({}, "https://dl.yardlet.app/site/arm64", { headers: { "user-agent": SAFARI } });
      expect(response.headers.get("location")).toBe("https://github.com/zzunkie/yardlet/releases/latest");
    }
  });

  it("answers unknown paths and methods", async () => {
    const site = fakeSite();
    expect((await call({}, "https://dl.yardlet.app/appcast.xml", { headers: { "user-agent": SPARKLE } })).status).toBe(404);
    expect(site).not.toHaveBeenCalled();
    expect((await call({}, "https://dl.yardlet.app/site/ppc")).status).toBe(404);
    expect((await call({}, "https://dl.yardlet.app/site/arm64", { method: "POST" })).status).toBe(405);
    expect((await call({}, "https://dl.yardlet.app/")).headers.get("location")).toBe("https://yardlet.app/");
  });
});

describe("site visits", () => {
  it("normalizes paths and traffic sources without storing full URLs", () => {
    expect(normalizeSitePath("/index.html")).toBe("/");
    expect(normalizeSitePath("/blog/index.html")).toBe("/blog/");
    expect(normalizeSitePath("/ko/index.html")).toBe("/ko/");
    expect(normalizeSitePath("/zh-Hans/blog/index.html")).toBe("/zh-Hans/blog/");
    expect(normalizeSitePath("/blog/post.html")).toBe("/blog/post.html");
    expect(sanitizeSitePath("/ko/blog/post.html")).toBe("/ko/blog/post.html");
    expect(sanitizeSitePath("/../etc/passwd")).toBeNull();
    expect(sanitizeSitePath("https://evil.example/x")).toBeNull();
    expect(sanitizeSource("old.reddit.com", "yardlet.app")).toBe("reddit.com");
    expect(sanitizeSource("utm:Substack", "yardlet.app")).toBe("utm:substack");
    expect(sanitizeSource("yardlet.app", "yardlet.app")).toBe("direct");
    expect(sanitizeSource("bad source!", "yardlet.app")).toBe("direct");

    expect(visitSource(new URL("https://yardlet.app/"), null, "yardlet.app")).toBe("direct");
    expect(visitSource(new URL("https://yardlet.app/"), "https://t.co/abc123", "yardlet.app")).toBe("x.com");
    expect(visitSource(new URL("https://yardlet.app/"), "https://www.google.co.kr/search?q=yardlet", "yardlet.app")).toBe("google.com");
    expect(visitSource(new URL("https://yardlet.app/blog/"), "https://yardlet.app/", "yardlet.app")).toBe("internal");
    expect(visitSource(new URL("https://yardlet.app/?utm_source=iOSDevWeekly"), "https://t.co/abc", "yardlet.app")).toBe("utm:iosdevweekly");
    expect(visitSource(new URL("https://yardlet.app/?utm_source=bad%20tag"), "https://news.ycombinator.com/item?id=1", "yardlet.app")).toBe(
      "news.ycombinator.com",
    );
    expect(isSiteBot("curl/8.7.1")).toBe(true);
    expect(isSiteBot(SAFARI)).toBe(false);
  });

  it("passes HTML pages unchanged and counts human visits by path and source", async () => {
    vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
      const req = new Request(input, init);
      const path = new URL(req.url).pathname;
      if (path === "/missing.html") return new Response("not found", { status: 404, headers: { "content-type": "text/html" } });
      return new Response("<html>ok</html>", { status: 200, headers: { "content-type": "text/html; charset=utf-8", etag: '"home"' } });
    });
    const { points, dataset } = metrics();

    const home = await call({ METRICS: dataset }, "https://yardlet.app/", {
      headers: { "user-agent": SAFARI, referer: "https://news.ycombinator.com/item?id=42" },
    });
    expect(home.status).toBe(200);
    expect(home.headers.get("etag")).toBe('"home"');
    expect(await home.text()).toBe("<html>ok</html>");

    await call({ METRICS: dataset }, "https://yardlet.app/", { headers: { "user-agent": "Googlebot/2.1" } });
    await call({ METRICS: dataset }, "https://yardlet.app/", { headers: { "user-agent": "curl/8.7.1" } });
    await call({ METRICS: dataset }, "https://yardlet.app/", { method: "HEAD", headers: { "user-agent": SAFARI } });
    await call({ METRICS: dataset }, "https://yardlet.app/missing.html", { headers: { "user-agent": SAFARI } });

    expect(points).toEqual([{ indexes: ["site.visit"], blobs: ["site.visit", "/", "news.ycombinator.com"], doubles: [1] }]);
  });
});

describe("site actions", () => {
  it("records same-origin conversion actions with sanitized source and paths", async () => {
    const { points, dataset } = metrics();
    const res = await call({ METRICS: dataset }, "https://yardlet.app/_e", {
      method: "POST",
      headers: {
        "user-agent": SAFARI,
        origin: "https://yardlet.app",
        referer: "https://yardlet.app/ko/",
        "content-type": "text/plain;charset=UTF-8",
      },
      body: JSON.stringify({
        e: "copy_brew",
        s: "t.co",
        l: "/ko/blog/what-is-code-mode.html",
        p: "/ko/index.html",
      }),
    });
    expect(res.status).toBe(204);
    expect(points).toEqual([
      {
        indexes: ["site.action"],
        blobs: ["site.action", "copy_brew", "x.com", "/ko/blog/what-is-code-mode.html", "/ko/"],
        doubles: [1],
      },
    ]);
  });

  it("rejects cross-origin posts and ignores unknown actions, bad payloads, and bots", async () => {
    const { points, dataset } = metrics();
    const cross = await call({ METRICS: dataset }, "https://yardlet.app/_e", {
      method: "POST",
      headers: { "user-agent": SAFARI, origin: "https://evil.example" },
      body: JSON.stringify({ e: "dl_arm64" }),
    });
    expect(cross.status).toBe(403);

    const wrongMethod = await call({ METRICS: dataset }, "https://yardlet.app/_e", {
      method: "GET",
      headers: { "user-agent": SAFARI },
    });
    expect(wrongMethod.status).toBe(405);

    for (const body of [JSON.stringify({ e: "unknown_event" }), "{bad json", "x".repeat(600)]) {
      const r = await call({ METRICS: dataset }, "https://yardlet.app/_e", {
        method: "POST",
        headers: { "user-agent": SAFARI, origin: "https://yardlet.app" },
        body,
      });
      expect(r.status).toBe(204);
    }

    const bot = await call({ METRICS: dataset }, "https://yardlet.app/_e", {
      method: "POST",
      headers: { "user-agent": "Googlebot/2.1", origin: "https://yardlet.app" },
      body: JSON.stringify({ e: "dl_arm64", s: "google.com", l: "/", p: "/" }),
    });
    expect(bot.status).toBe(204);
    expect(points).toEqual([]);
  });
});

describe("active counts", () => {
  const APP = "Yardlet/0.11.32";

  function ping(env: EdgeEnv, body: unknown, init: RequestInit = {}): Promise<Response> {
    return call(env, "https://yardlet.app/_p", {
      method: "POST",
      headers: { "user-agent": APP, "content-type": "application/json", "cf-connecting-ip": "203.0.113.9", ...(init.headers ?? {}) },
      body: typeof body === "string" ? body : JSON.stringify(body),
      ...(init.method ? { method: init.method } : {}),
    });
  }

  it("counts one point per ping with platform, architecture, version and day, week and month flags", async () => {
    const { points, dataset } = metrics();
    const pings = [
      { platform: "macos", arch: "arm64", version: "0.11.32", d: true, w: true, m: true },
      { platform: "macos", arch: "x86_64", version: "0.11.32", d: true, w: false, m: false },
      { platform: "windows", arch: "x86_64", version: "1.0", d: false, w: true, m: false },
      { platform: "windows", arch: "arm64", version: "1.2.3.4", d: false, w: false, m: true },
    ];
    for (const body of pings) {
      const response = await ping({ METRICS: dataset }, body);
      expect(response.status).toBe(204);
      expect(response.headers.get("cache-control")).toBe("no-store");
    }
    expect(points).toEqual([
      { indexes: ["app.active"], blobs: ["app.active", "macos", "arm64", "0.11.32"], doubles: [1, 1, 1] },
      { indexes: ["app.active"], blobs: ["app.active", "macos", "x86_64", "0.11.32"], doubles: [1, 0, 0] },
      { indexes: ["app.active"], blobs: ["app.active", "windows", "x86_64", "1.0"], doubles: [0, 1, 0] },
      { indexes: ["app.active"], blobs: ["app.active", "windows", "arm64", "1.2.3.4"], doubles: [0, 0, 1] },
    ]);
    expect(JSON.stringify(points)).not.toContain("203.0.113.9");
  });

  it("ignores bots, other clients, malformed or oversized bodies, and pings with nothing new", async () => {
    const { points, dataset } = metrics();
    const good = { platform: "macos", arch: "arm64", version: "0.11.32", d: true, w: false, m: false };
    for (const agent of [SAFARI, "Googlebot/2.1", "curl/8.7.1", "Yardlet/0.11.32 curl/8.7.1", ""]) {
      expect((await ping({ METRICS: dataset }, good, { headers: { "user-agent": agent } })).status).toBe(204);
    }
    for (const body of [
      { ...good, platform: "linux" },
      { ...good, arch: "aarch64" },
      { ...good, version: "0.11.32-beta" },
      { ...good, version: "1" },
      { ...good, version: 11 },
      { ...good, d: "true" },
      { ...good, w: 1 },
      { platform: "macos", arch: "arm64", version: "0.11.32", d: true },
      { ...good, d: false, w: false, m: false },
      [good],
      "{bad json",
      "",
      JSON.stringify({ ...good, pad: "x".repeat(200) }),
    ]) {
      const response = await ping({ METRICS: dataset }, body);
      expect(response.status).toBe(204);
      expect(response.headers.get("cache-control")).toBe("no-store");
    }
    expect(points).toEqual([]);
  });

  it("answers other methods with 405 and counts nothing without a dataset", async () => {
    const { points, dataset } = metrics();
    for (const method of ["GET", "PUT"]) {
      const response = await call({ METRICS: dataset }, "https://yardlet.app/_p", { method, headers: { "user-agent": "Yardlet/0.11.32" } });
      expect(response.status).toBe(405);
      expect(response.headers.get("allow")).toBe("POST");
    }
    expect(points).toEqual([]);
    const response = await ping({}, { platform: "macos", arch: "arm64", version: "0.11.32", d: true, w: true, m: true });
    expect(response.status).toBe(204);
  });
});
