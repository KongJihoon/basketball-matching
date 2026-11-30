import http from 'k6/http';
import { check } from 'k6';

const BASE_URL = (
    __ENV.BASE_URL || 'http://localhost:8080'
).replace(/\/$/, '');

const TEST_PHASE = __ENV.TEST_PHASE || 'before';
const TEST_MODE = __ENV.TEST_MODE || 'smoke';
const TEST_RUN = __ENV.TEST_RUN || 'run-01';

const REQUEST_PATH =
    '/api/v1/games'
    + '?page=0'
    + '&size=10'
    + '&cityName=SEOUL'
    + '&gameStatus=RECRUITING'
    + '&matchFormat=FIVE_ON_FIVE'
    + '&fieldStatus=OUTDOOR'
    + '&sortType=LATEST';

const REQUEST_URL = `${BASE_URL}${REQUEST_PATH}`;

const TEST_PROFILES = {
    smoke: {
        rate: 1,
        duration: '10s',
        preAllocatedVUs: 1,
        maxVUs: 5,
    },
    warmup: {
        rate: 10,
        duration: '30s',
        preAllocatedVUs: 10,
        maxVUs: 30,
    },
    baseline: {
        rate: 50,
        duration: '3m',
        preAllocatedVUs: 50,
        maxVUs: 200,
    },
};

const profile = TEST_PROFILES[TEST_MODE];

if (!profile) {
    throw new Error(
        'TEST_MODE는 smoke, warmup, baseline 중 하나여야 합니다.'
    );
}

if (!['before', 'after'].includes(TEST_PHASE)) {
    throw new Error('TEST_PHASE는 before 또는 after여야 합니다.');
}

if (!/^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(BASE_URL)) {
    throw new Error('이번 테스트는 로컬 HTTP 서버에서만 실행합니다.');
}

const TEST_TAGS = {
    application: 'basketball-matching',
    test_name: 'game-list-filter-latest-retest',
    endpoint: 'game-list',
    query_case: 'full-filter-latest',
    test_phase: TEST_PHASE,
    test_mode: TEST_MODE,
    test_run: TEST_RUN,
};

export const options = {
    scenarios: {
        game_list_api: {
            executor: 'constant-arrival-rate',
            rate: profile.rate,
            timeUnit: '1s',
            duration: profile.duration,
            preAllocatedVUs: profile.preAllocatedVUs,
            maxVUs: profile.maxVUs,
            gracefulStop: '10s',
            tags: {
                ...TEST_TAGS,
                scenario_name: 'game-list-api',
            },
        },
    },

    discardResponseBodies: true,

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
        'http_req_failed{endpoint:game-list}': [
            'rate<0.01',
        ],
        'http_req_duration{endpoint:game-list}': [
            'p(95)<1000',
        ],
        'checks{endpoint:game-list}': [
            'rate>0.99',
        ],
        dropped_iterations: [
            'count==0',
        ],
    },

    tags: TEST_TAGS,
};

export function setup() {
    const metadata = {
        requestUrl: REQUEST_URL,
        queryCase: 'full-filter-latest',
        testPhase: TEST_PHASE,
        testMode: TEST_MODE,
        testRun: TEST_RUN,
        profile,
        startedAtUtc: new Date().toISOString(),
    };

    console.log(`실제 요청 URL: ${REQUEST_URL}`);
    console.log(`측정 설정: ${JSON.stringify(metadata)}`);

    return metadata;
}

export default function getGameList() {
    const response = http.get(REQUEST_URL, {
        headers: {
            Accept: 'application/json',
        },
        tags: {
            ...TEST_TAGS,
            name: 'GET /api/v1/games',
        },
        timeout: '10s',
    });

    check(
        response,
        {
            '복합 필터 최신순 목록 응답이 200이다':
                (result) => result.status === 200,
        },
        TEST_TAGS,
    );
}