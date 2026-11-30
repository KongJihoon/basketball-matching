import http from 'k6/http';
import { check } from 'k6';
import { Counter, Rate } from 'k6/metrics';

// ============================================================
// 1. 기본 설정
// ============================================================

const BASE_URL = (
    __ENV.BASE_URL || 'http://localhost:8080'
).replace(/\/$/, '');

const TEST_MODE = __ENV.TEST_MODE || 'smoke';
const TEST_RUN = __ENV.TEST_RUN || 'run-01';
const TEST_PHASE = 'dto-projection';

const TEST_EMAIL =
    __ENV.TEST_EMAIL || 'perf-my-game-user@example.test';

const TEST_PASSWORD =
    __ENV.TEST_PASSWORD || 'Perf@1234';

const PAGE_SIZE = Number(__ENV.PAGE_SIZE || 100);
const P95_LIMIT_MS = Number(__ENV.P95_LIMIT_MS || 5000);

const ENDPOINT_TAG = 'my-game-list-upcoming';

const REQUEST_PATH =
    `/api/v1/mypage/games/upcoming?page=0&size=${PAGE_SIZE}`;

if (!/^https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(BASE_URL)) {
    throw new Error('이번 스크립트는 로컬 서버에서만 실행합니다.');
}

if (!Number.isInteger(PAGE_SIZE) || PAGE_SIZE < 1 || PAGE_SIZE > 100) {
    throw new Error('PAGE_SIZE는 1~100 정수여야 합니다.');
}

if (!Number.isFinite(P95_LIMIT_MS) || P95_LIMIT_MS <= 0) {
    throw new Error('P95_LIMIT_MS는 양수여야 합니다.');
}

// ============================================================
// 2. 부하 프로필
//
// baseline·stress는 기존 Fetch Join 스크립트와 동일.
// warmup은 이번 실행 절차에서 사용할 별도 준비 구간.
// ============================================================

const TEST_PROFILES = {
    smoke: {
        startRate: 1,
        preAllocatedVUs: 2,
        maxVUs: 10,
        stages: [
            { target: 1, duration: '10s' },
        ],
    },

    warmup: {
        startRate: 10,
        preAllocatedVUs: 100,
        maxVUs: 300,
        stages: [
            { target: 10, duration: '1m' },
        ],
    },

    baseline: {
        startRate: 5,
        preAllocatedVUs: 100,
        maxVUs: 300,
        stages: [
            { target: 5, duration: '30s' },
            { target: 10, duration: '30s' },
            { target: 20, duration: '1m' },
            { target: 30, duration: '1m' },
            { target: 0, duration: '15s' },
        ],
    },

    stress: {
        startRate: 30,
        preAllocatedVUs: 100,
        maxVUs: 500,
        stages: [
            { target: 30, duration: '30s' },
            { target: 50, duration: '30s' },
            { target: 100, duration: '1m' },
            { target: 150, duration: '1m' },
            { target: 200, duration: '1m' },
            { target: 0, duration: '15s' },
        ],
    },
};

const profile = TEST_PROFILES[TEST_MODE];

if (!profile) {
    throw new Error(
        'TEST_MODE는 smoke, warmup, baseline, stress 중 하나여야 합니다.'
    );
}

// ============================================================
// 3. 기존과 동일한 사용자 정의 지표
// ============================================================

const expectedPageSizeRate =
    new Rate('my_game_list_expected_page_size');

const systemErrorCount =
    new Counter('my_game_list_system_error');

const unexpectedResponseCount =
    new Counter('my_game_list_unexpected_response');

// ============================================================
// 4. 실행 설정
// ============================================================

export const options = {
    setupTimeout: '30s',

    scenarios: {
        my_game_list_query: {
            executor: 'ramping-arrival-rate',
            exec: 'getUpcomingGames',
            startRate: profile.startRate,
            timeUnit: '1s',
            preAllocatedVUs: profile.preAllocatedVUs,
            maxVUs: profile.maxVUs,
            stages: profile.stages,
            gracefulStop: '15s',

            tags: {
                scenario_name: 'my-game-list-query',
                endpoint: ENDPOINT_TAG,
                test_mode: TEST_MODE,
                test_phase: TEST_PHASE,
                test_run: TEST_RUN,
                page_size: String(PAGE_SIZE),
            },
        },
    },

    summaryTrendStats: [
        'avg',
        'min',
        'med',
        'max',
        'p(90)',
        'p(95)',
        'p(99)',
    ],

    thresholds: {
        [`http_req_failed{endpoint:${ENDPOINT_TAG}}`]: [
            'rate<0.01',
        ],
        [`http_req_duration{endpoint:${ENDPOINT_TAG}}`]: [
            `p(95)<${P95_LIMIT_MS}`,
        ],
        [`checks{endpoint:${ENDPOINT_TAG}}`]: [
            'rate>0.99',
        ],
        my_game_list_expected_page_size: [
            'rate>0.99',
        ],
        my_game_list_system_error: [
            'count==0',
        ],
        my_game_list_unexpected_response: [
            'count==0',
        ],
        dropped_iterations: [
            'count==0',
        ],
    },

    tags: {
        application: 'basketball-matching',
        test_name: 'my-game-list-dto-projection',
        test_mode: TEST_MODE,
        test_phase: TEST_PHASE,
        test_run: TEST_RUN,
        page_size: String(PAGE_SIZE),
    },
};

function parseResponseBody(response) {
    try {
        return response.json();
    } catch {
        return null;
    }
}

// ============================================================
// 5. CSRF 로그인 및 데이터 확인
//
// setup의 요청에는 별도 endpoint 태그를 사용해
// 목록 API 응답시간 집계와 구분한다.
// ============================================================

export function setup() {
    const csrfResponse = http.get(
        `${BASE_URL}/api/v1/auth/csrf`,
        {
            tags: { endpoint: 'my-game-list-csrf' },
            timeout: '10s',
        }
    );

    const csrfBody = parseResponseBody(csrfResponse);

    if (
        csrfResponse.status !== 200
        || typeof csrfBody?.headerName !== 'string'
        || typeof csrfBody?.token !== 'string'
        || !csrfBody.headerName
        || !csrfBody.token
    ) {
        throw new Error(
            `CSRF 토큰 조회 실패: status=${csrfResponse.status}`
        );
    }

    // k6가 CSRF 응답 쿠키를 같은 실행 컨텍스트의
    // 다음 로그인 요청에 자동으로 전달한다.
    const loginResponse = http.post(
        `${BASE_URL}/api/v1/auth/login`,
        JSON.stringify({
            email: TEST_EMAIL,
            password: TEST_PASSWORD,
        }),
        {
            headers: {
                'Content-Type': 'application/json',
                [csrfBody.headerName]: csrfBody.token,
            },
            tags: { endpoint: 'my-game-list-login' },
            timeout: '10s',
        }
    );

    const loginBody = parseResponseBody(loginResponse);
    const accessToken = loginBody?.data?.accessToken;

    const loginSucceeded = check(
        loginResponse,
        {
            '테스트 사용자 로그인이 성공했다': (response) =>
                response.status === 200
                && typeof accessToken === 'string'
                && accessToken.length > 0,
        },
        { endpoint: 'my-game-list-login' }
    );

    if (!loginSucceeded) {
        throw new Error(
            `테스트 사용자 로그인 실패: status=${loginResponse.status}`
        );
    }

    const validationResponse = http.get(
        `${BASE_URL}${REQUEST_PATH}`,
        {
            headers: {
                Authorization: `Bearer ${accessToken}`,
                Accept: 'application/json',
            },
            tags: { endpoint: 'my-game-list-setup-validation' },
            timeout: '10s',
        }
    );

    const page = parseResponseBody(validationResponse)?.data;

    if (
        validationResponse.status !== 200
        || page?.numberOfElements !== PAGE_SIZE
        || page?.totalElements !== 100
    ) {
        throw new Error(
            '데이터 사전 검증 실패: '
            + `status=${validationResponse.status}, `
            + `returned=${page?.numberOfElements}, `
            + `total=${page?.totalElements}`
        );
    }

    return { accessToken };
}

// ============================================================
// 6. 실제 부하 요청
//
// 기존과 동일하게 상태·페이지 크기·서버 오류를 검증한다.
// ============================================================

export function getUpcomingGames(testData) {
    const response = http.get(
        `${BASE_URL}${REQUEST_PATH}`,
        {
            headers: {
                Authorization: `Bearer ${testData.accessToken}`,
                Accept: 'application/json',
            },
            tags: {
                name: 'GET /api/v1/mypage/games/upcoming',
                endpoint: ENDPOINT_TAG,
                test_phase: TEST_PHASE,
                test_run: TEST_RUN,
                page_size: String(PAGE_SIZE),
            },
            timeout: '10s',
        }
    );

    const responseBody = parseResponseBody(response);

    const statusSucceeded = response.status === 200;

    const expectedSizeReturned =
        responseBody?.data?.numberOfElements === PAGE_SIZE;

    const isSystemError =
        response.status === 0 || response.status >= 500;

    const isUnexpectedResponse =
        !statusSucceeded && !isSystemError;

    expectedPageSizeRate.add(expectedSizeReturned);
    systemErrorCount.add(isSystemError ? 1 : 0);
    unexpectedResponseCount.add(isUnexpectedResponse ? 1 : 0);

    check(
        response,
        {
            '내 예정 경기 목록 응답이 200이다':
                () => statusSucceeded,
            '예상한 페이지 크기를 반환했다':
                () => expectedSizeReturned,
            '서버 오류가 발생하지 않았다':
                () => !isSystemError,
        },
        {
            endpoint: ENDPOINT_TAG,
            test_phase: TEST_PHASE,
            test_run: TEST_RUN,
        }
    );
}