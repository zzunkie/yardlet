declare namespace Cloudflare {
  interface GlobalProps {
    mainModule: typeof import("./index");
    durableNamespaces: "Room" | "Account" | "FeedbackSubmission";
  }
  interface Env {
    ROOM: DurableObjectNamespace<import("./room").Room>;
    ACCOUNT: DurableObjectNamespace<import("./account").Account>;
    FEEDBACK: DurableObjectNamespace<import("./feedback").FeedbackSubmission>;
    FEEDBACK_MAIL?: SendEmail;
    FEEDBACK_FROM?: string;
    FEEDBACK_TO?: string;
    FEEDBACK_LIMIT?: RateLimit;
    FEEDBACK_GLOBAL_LIMIT?: RateLimit;
    METRICS?: AnalyticsEngineDataset;
    METRICS_EXCLUDE_ROOMS?: string;
    METRICS_EXCLUDE_ACCOUNTS?: string;
    FCM_SERVICE_ACCOUNT?: string;
    FCM_PROJECT_ID?: string;
    APNS_KEY?: string;
    APNS_KEY_ID?: string;
    APNS_TEAM_ID?: string;
    APNS_TOPIC?: string;
    GITHUB_CLIENT_ID?: string;
    GITHUB_CLIENT_SECRET?: string;
    GOOGLE_CLIENT_ID?: string;
    GOOGLE_CLIENT_SECRET?: string;
    AUTH_STATE_SECRET?: string;
    PUBLIC_URL?: string;
  }
}

interface Env extends Cloudflare.Env {}
