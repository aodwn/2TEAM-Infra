import http from 'k6/http';
import { sleep, check } from 'k6';

// EKS ALB DNS: k6 실행 시 환경변수로 주입 (HTTP 80포트, Host 헤더로 nginx 라우팅)
// 실행: k6 run -e EKS_ALB=k8s-ingressn-..elb.ap-northeast-2.amazonaws.com docs/load-test.js
const EKS_ALB = __ENV.EKS_ALB || 'k8s-ingressn-ingressn-e38acd778b-9291c88088ba6ea4.elb.ap-northeast-2.amazonaws.com';

const ONPREM_URL = 'https://core-flow.site';
const CLOUD_URL  = `http://${EKS_ALB}`;

const LOGIN_PAYLOAD = JSON.stringify({ userId: 'kimgooksae', password: 'password123' });

export const options = {
  scenarios: {
    // Phase 1 (0~5분): 200 VU ONPREM → HPA 6/6 도달 + burst.sh 트리거
    // Phase 2 (5~10분): 120 VU ONPREM 유지 (60%)
    onprem: {
      executor: 'ramping-vus',
      stages: [
        { duration: '30s',  target: 200 },  // 급상승
        { duration: '4m30s', target: 200 }, // 고점 유지
        { duration: '30s',  target: 120 },  // 빠른 전환
        { duration: '4m30s', target: 120 }, // 안정화
      ],
      exec: 'onpremScenario',
    },
    // Phase 2 (5~10분): 80 VU EKS (40%)
    cloud: {
      executor: 'constant-vus',
      vus: 80,
      duration: '5m',
      startTime: '5m',
      exec: 'cloudScenario',
    },
  },
  insecureSkipTLSVerify: true,
};

// ── VU별 세션 상태 (모듈 레벨 변수 = k6에서 VU별 독립 런타임) ──
let onpremSession = null;
let cloudSession  = null;

function login(baseUrl, isCloud = false) {
  const headers = { 'Content-Type': 'application/json' };
  if (isCloud) headers['Host'] = 'core-flow.site';

  const res = http.post(
    `${baseUrl}/api/v1/auth/login`,
    LOGIN_PAYLOAD,
    { headers }
  );

  const cookies = (res.cookies || {})['SESSION'] || [];
  if (cookies.length === 0) {
    console.error(`[VU ${__VU}] 로그인 실패 [${baseUrl}] — status: ${res.status}`);
    return null;
  }
  return cookies[0].value;
}

function runRequests(baseUrl, session, scenarioName, isCloud = false) {
  const headers = {
    Cookie: `SESSION=${session}`,
    'Content-Type': 'application/json',
  };
  if (isCloud) headers['Host'] = 'core-flow.site';

  const params = { headers, tags: { scenario: scenarioName } };

  const iter = __ITER % 4;
  let res;
  if (iter === 0) {
    // 세액 계산 (연산 집약적 — CPU 부하)
    res = http.post(
      `${baseUrl}/api/v1/adjustment/calculate`,
      JSON.stringify({ taxYear: 2024 }),
      params
    );
  } else if (iter === 1) {
    res = http.get(`${baseUrl}/api/v1/dashboard/summary`, params);
  } else if (iter === 2) {
    res = http.get(`${baseUrl}/api/v1/payment/summary`, params);
  } else {
    res = http.get(`${baseUrl}/api/v1/business/summary`, params);
  }

  check(res, { [`[${scenarioName}] status 200`]: (r) => r.status === 200 });

  // 401 시 세션 무효화 → 다음 iteration 첫 줄에서 재로그인
  if (res.status === 401) {
    return null;
  }

  sleep(0.1);
  return session;
}

export function onpremScenario() {
  // VU 최초 실행 또는 401 후 세션 재발급
  if (!onpremSession) {
    onpremSession = login(ONPREM_URL);
    if (!onpremSession) { sleep(1); return; }
  }
  onpremSession = runRequests(ONPREM_URL, onpremSession, 'onprem');
}

export function cloudScenario() {
  if (!cloudSession) {
    cloudSession = login(CLOUD_URL, true);
    if (!cloudSession) { sleep(1); return; }
  }
  cloudSession = runRequests(CLOUD_URL, cloudSession, 'cloud', true);
}
