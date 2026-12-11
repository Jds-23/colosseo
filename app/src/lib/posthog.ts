import posthog from "posthog-js";

const token = import.meta.env.VITE_POSTHOG_PROJECT_TOKEN;

if (token) {
  posthog.init(token, {
    api_host: "/ingest",
    ui_host: "https://us.posthog.com",
    capture_exceptions: true,
    logs: {
      serviceName: "colosseo-web",
      environment: import.meta.env.MODE,
    },
  });
}

export const track = (event: string, properties?: Record<string, unknown>) => {
  if (posthog.__loaded) posthog.capture(event, properties);
};

type LogLevel = "info" | "warn" | "error";
export const log = (level: LogLevel, message: string, attributes?: Record<string, unknown>) => {
  if (!posthog.__loaded) return;
  try {
    posthog.logger[level](message, attributes as Record<string, string | number | boolean>);
  } catch {}
};

export { posthog };
