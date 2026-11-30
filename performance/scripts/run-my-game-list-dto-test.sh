#!/usr/bin/env bash

set -euo pipefail

# 임시 결과에 인증 정보가 들어갈 수 있으므로 파일 권한 제한
umask 077

SCRIPT_DIRECTORY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIRECTORY}/../.." && pwd)"

BASE_URL="${BASE_URL:-http://localhost:8080}"
BASE_URL="${BASE_URL%/}"

TEST_MODE="${TEST_MODE:-smoke}"
TEST_RUN="${TEST_RUN:-run-01}"

TEST_EMAIL="${TEST_EMAIL:-perf-my-game-user@example.test}"
TEST_PASSWORD="${TEST_PASSWORD:-Perf@1234}"

PAGE_SIZE="${PAGE_SIZE:-100}"
P95_LIMIT_MS="${P95_LIMIT_MS:-5000}"

ENABLE_PROMETHEUS="${ENABLE_PROMETHEUS:-true}"
OVERWRITE="${OVERWRITE:-false}"

PROMETHEUS_REMOTE_WRITE_URL="${PROMETHEUS_REMOTE_WRITE_URL:-http://localhost:9090/api/v1/write}"
PROMETHEUS_TREND_STATS="${PROMETHEUS_TREND_STATS:-p(90),p(95),p(99),min,max,avg}"

K6_SCRIPT="${PROJECT_ROOT}/performance/k6/my-game-list-dto-projection-test.js"
RESULT_DIRECTORY="${PROJECT_ROOT}/performance/results/my-game-list-dto-projection/k6"

for required_command in k6 curl jq; do
    if ! command -v "${required_command}" >/dev/null 2>&1; then
        echo "필수 명령어가 없습니다: ${required_command}" >&2
        exit 1
    fi
done

case "${TEST_MODE}" in
    smoke)
        SUMMARY_NAME="smoke-summary.json"
        ;;
    warmup)
        SUMMARY_NAME="warmup-summary.json"
        ;;
    baseline)
        SUMMARY_NAME="${TEST_RUN}-summary.json"
        ;;
    stress)
        SUMMARY_NAME="stress-${TEST_RUN}-summary.json"
        ;;
    *)
        echo "TEST_MODE: smoke, warmup, baseline, stress 중 선택하세요." >&2
        exit 1
        ;;
esac

if ! [[ "${TEST_RUN}" =~ ^[A-Za-z0-9_-]+$ ]]; then
    echo "TEST_RUN에는 영문·숫자·밑줄·하이픈만 사용하세요." >&2
    exit 1
fi

if ! [[ "${PAGE_SIZE}" =~ ^[0-9]+$ ]] \
    || [[ "${PAGE_SIZE}" -lt 1 ]] \
    || [[ "${PAGE_SIZE}" -gt 100 ]]; then
    echo "PAGE_SIZE는 1~100 정수여야 합니다." >&2
    exit 1
fi

for boolean_value in "${ENABLE_PROMETHEUS}" "${OVERWRITE}"; do
    case "${boolean_value}" in
        true|false)
            ;;
        *)
            echo "ENABLE_PROMETHEUS·OVERWRITE는 true 또는 false여야 합니다." >&2
            exit 1
            ;;
    esac
done

if [[ ! -f "${K6_SCRIPT}" ]]; then
    echo "k6 파일을 찾을 수 없습니다: ${K6_SCRIPT}" >&2
    exit 1
fi

health_response="$(
    curl -fsS \
        --connect-timeout 5 \
        --max-time 15 \
        "${BASE_URL}/actuator/health"
)"

if ! printf '%s' "${health_response}" \
    | jq -e '.status == "UP"' >/dev/null; then
    echo "Spring Boot 서버 상태가 UP이 아닙니다." >&2
    exit 1
fi

if [[ "${ENABLE_PROMETHEUS}" == "true" ]]; then
    curl -fsS \
        --connect-timeout 5 \
        --max-time 15 \
        'http://localhost:9090/-/ready' >/dev/null
fi

mkdir -p "${RESULT_DIRECTORY}"

SUMMARY_FILE="${RESULT_DIRECTORY}/${SUMMARY_NAME}"
ENVIRONMENT_FILE="${SUMMARY_FILE%.json}-environment.txt"

if [[ -f "${SUMMARY_FILE}" && "${OVERWRITE}" != "true" ]]; then
    echo "이미 결과 파일이 존재합니다: ${SUMMARY_FILE}" >&2
    echo "재측정 시 다른 TEST_RUN을 사용하거나 OVERWRITE=true를 지정하세요." >&2
    exit 1
fi

MY_GAME_TEMP_DIRECTORY="$(mktemp -d)"
RAW_SUMMARY_FILE="${MY_GAME_TEMP_DIRECTORY}/summary.json"

trap 'rm -rf "${MY_GAME_TEMP_DIRECTORY}"' EXIT

TEST_ID="my-game-list-dto-${TEST_MODE}-${TEST_RUN}"

K6_OUTPUT_ARGUMENTS=()

if [[ "${ENABLE_PROMETHEUS}" == "true" ]]; then
    K6_OUTPUT_ARGUMENTS+=(--out experimental-prometheus-rw)
fi

# 실행 버전·시각·설정을 기록한다. 비밀번호·토큰은 기록하지 않는다.
{
    date -u '+started_at_utc=%Y-%m-%dT%H:%M:%SZ'
    k6 version
    printf 'test_mode=%s\n' "${TEST_MODE}"
    printf 'test_run=%s\n' "${TEST_RUN}"
    printf 'page_size=%s\n' "${PAGE_SIZE}"
    printf 'base_url=%s\n' "${BASE_URL}"
    printf 'prometheus_enabled=%s\n' "${ENABLE_PROMETHEUS}"
    printf 'p95_limit_ms=%s\n' "${P95_LIMIT_MS}"
} > "${ENVIRONMENT_FILE}"

echo "실행 모드: ${TEST_MODE}"
echo "실행 회차: ${TEST_RUN}"
echo "페이지 크기: ${PAGE_SIZE}"
echo "결과 파일: ${SUMMARY_FILE}"

set +e

BASE_URL="${BASE_URL}" \
TEST_MODE="${TEST_MODE}" \
TEST_RUN="${TEST_RUN}" \
TEST_EMAIL="${TEST_EMAIL}" \
TEST_PASSWORD="${TEST_PASSWORD}" \
PAGE_SIZE="${PAGE_SIZE}" \
P95_LIMIT_MS="${P95_LIMIT_MS}" \
K6_PROMETHEUS_RW_SERVER_URL="${PROMETHEUS_REMOTE_WRITE_URL}" \
K6_PROMETHEUS_RW_TREND_STATS="${PROMETHEUS_TREND_STATS}" \
k6 run \
    "${K6_OUTPUT_ARGUMENTS[@]}" \
    --tag "testid=${TEST_ID}" \
    --summary-export="${RAW_SUMMARY_FILE}" \
    "${K6_SCRIPT}"

K6_EXIT_CODE=$?

set -e

if [[ -f "${RAW_SUMMARY_FILE}" ]]; then
    jq 'del(.setup_data)' \
        "${RAW_SUMMARY_FILE}" \
        > "${SUMMARY_FILE}"
else
    echo "결과 JSON이 생성되지 않았습니다. k6 오류를 확인하세요." >&2
    exit 1
fi

date -u '+finished_at_utc=%Y-%m-%dT%H:%M:%SZ' \
    >> "${ENVIRONMENT_FILE}"

printf 'k6_exit_code=%s\n' "${K6_EXIT_CODE}" \
    >> "${ENVIRONMENT_FILE}"

echo "k6 종료 코드: ${K6_EXIT_CODE}"
echo "결과 JSON: ${SUMMARY_FILE}"
echo "실행 환경 기록: ${ENVIRONMENT_FILE}"

exit "${K6_EXIT_CODE}"