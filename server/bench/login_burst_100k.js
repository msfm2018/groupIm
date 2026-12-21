import http from "k6/http";
import { check } from "k6";
import { SharedArray } from "k6/data";
import { Rate, Counter } from "k6/metrics";
import exec from "k6/execution";

const accountsPath = __ENV.LOGIN_ACCOUNTS_FILE;
if (!accountsPath) {
  throw new Error("Set LOGIN_ACCOUNTS_FILE to a JSON array containing 100000 unique username/password pairs.");
}

const accounts = new SharedArray("login accounts", () => JSON.parse(open(accountsPath)));
if (accounts.length !== 100000) {
  throw new Error(`Expected exactly 100000 pre-provisioned accounts, got ${accounts.length}.`);
}

const successRate = new Rate("login_success_rate");
const successCount = new Counter("login_success_count");
const overloadCount = new Counter("login_overload_count");
const rateLimitedCount = new Counter("login_rate_limited_count");

export const options = {
  scenarios: {
    login_burst_100k: {
      executor: "constant-arrival-rate",
      rate: 20000,
      timeUnit: "1s",
      duration: "5s",
      preAllocatedVUs: Number(__ENV.PREALLOCATED_VUS || 10000),
      maxVUs: 100000,
      gracefulStop: "2m",
    },
  },
  thresholds: {
    dropped_iterations: ["count==0"],
    login_success_rate: ["rate==1"],
    http_req_duration: ["p(95)<10000", "p(99)<30000"],
  },
};

const baseUrl = (__ENV.LOGIN_URL || "http://127.0.0.1:8080").replace(/\/$/, "");

export default function () {
  const index = exec.scenario.iterationInTest;
  const account = accounts[index];
  const response = http.post(
    `${baseUrl}/login`,
    JSON.stringify({ username: account.username, password: account.password }),
    {
      headers: { "Content-Type": "application/json" },
      timeout: "2m",
      noConnectionReuse: __ENV.NO_CONNECTION_REUSE !== "false",
      tags: { endpoint: "login", scenario: "burst_100k" },
    }
  );

  const ok = response.status === 200;
  successRate.add(ok);
  if (ok) successCount.add(1);
  if (response.status === 503) overloadCount.add(1);
  if (response.status === 429) rateLimitedCount.add(1);
  check(response, {
    "login returns 200": (r) => r.status === 200,
  });
}
