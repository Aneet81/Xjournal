import { defineRailway, github, project, service } from "railway/iac";

// Preparation only. No automatic apply workflow; approval of a merge is not deployment approval.
export default defineRailway((ctx) => {
  if (ctx.projectId !== "7fd2f655-f144-443d-aa70-26a8e6ee384f" ||
      ctx.environmentId !== "1af6f522-2737-4d4c-9899-f118af73bdd3") {
    throw new Error("Review the explicit Railway project/environment before planning.");
  }
  const make = (name, kind, region) => service(name, {
    source: github("Aneet81/Xjournal", { branch: "main", rootDirectory: "/", checkSuites: true }),
    build: { builder: "DOCKERFILE", dockerfilePath: "server/live-gateway/Dockerfile" },
    deploy: {
      startCommand: "node journal-service-start.mjs", healthcheckPath: "/healthz",
      healthcheckTimeout: 60, sleepApplication: false, restartPolicyType: "ON_FAILURE",
      restartPolicyMaxRetries: 10, overlapSeconds: 0, drainingSeconds: 900,
      multiRegionConfig: { [region]: { numReplicas: 1 } }, preDeployCommand: [],
      limitOverride: { containers: { cpu: 1, memoryBytes: 536870912 } },
    },
    env: {
      JOURNAL_SERVICE_ENABLED: "1", JOURNAL_SERVICE_KIND: kind,
      JOURNAL_SERVICE_HOST_GROUP: "railway:" + region, BIND_HOST: "0.0.0.0",
      XJOURNAL_TALK_OPENAI_ENABLED: "1", NODE_ENV: "production",
      RAILWAY_DOCKERFILE_PATH: "server/live-gateway/Dockerfile",
      OPENAI_PROJECT_ID: "proj_flpHOl2DVUJT8jbRtkCz8ZEt",
      SUPABASE_URL: ctx.shared.SUPABASE_URL,
      SUPABASE_SERVICE_ROLE_KEY: ctx.shared.SUPABASE_SERVICE_ROLE_KEY,
      OPENAI_API_KEY: ctx.shared.OPENAI_API_KEY,
      JOURNAL_SERVICE_SECRET: ctx.shared.JOURNAL_SERVICE_SECRET,
    },
  });
  return project("mellow-enjoyment", {
    resources: [make("Xjournal", "supervisor", "us-east4-eqdc4a"),
      make("Xjournal Watchdog", "watchdog", "us-west2")],
  });
});
