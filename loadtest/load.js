// Нагрузочное тестирование HAProxy + 3 реплики chat-api (Этап 6.3).
// Запуск: docker compose --profile loadtest run --rm k6
import http from "k6/http";
import { check, sleep } from "k6";
import { Counter } from "k6/metrics";

const byReplica = new Counter("requests_by_replica");

export const options = {
  vus: 15,          // 15 одновременных виртуальных пользователей
  duration: "15s",  // длительность теста
  thresholds: {
    http_req_failed: ["rate<0.01"],   // менее 1% ошибок
    http_req_duration: ["p(95)<500"], // 95% ответов быстрее 500 мс
  },
};

export default function () {
  const res = http.get("http://haproxy:80/api/hello");
  check(res, {
    "status is 200": (r) => r.status === 200,
    "hello-world body": (r) => r.body.includes("hello-world"),
  });
  const replica = res.headers["X-Served-By"] || "unknown";
  byReplica.add(1, { replica });
  sleep(0.1);
}
