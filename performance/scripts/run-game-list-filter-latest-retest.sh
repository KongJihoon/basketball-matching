#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIRECTORY="$(
    cd "$(dirname "${BASH_SOURCE[0]}")"
    pwd
)"

PROJECT_ROOT="$(
    cd "${SCRIPT_DIRECTORY}/../.."
    pwd
)"

BASE_URL="${BASE_URL:-http://localhost:8080}"
BASE_URL="${BASE_URL%/}"

TEST_PHASE="${TEST_PHASE:-before}"
TEST_MODE="${TEST_MODE:-smoke}"
TEST_RUN="${TEST_RUN:-run-01}"

ENABLE_PROMETHEUS="${ENABLE_PROMETHEUS:-true}"

K6_SCRIPT="${PROJECT_ROOT}/performance/k6/game-list-filter-latest-retest.js"

RESULT_DIRECTORY="${PROJECT_ROOT}/performance/results/game-list-filter-latest-retest-2026-11-25/${TEST_PHASE}/k6"

RESULT_PREFIX="${TEST_MODE}-${TEST_RUN}"

SUMMARY_FILE="${RESULT_DIRECTORY}/${RESULT_PREFIX}-summary.json"
ENVIRONMENT_FILE="${RESULT_DIRECTORY}/${RESULT_PREFIX}-environment.txt"
SCRIPT_COPY="${RESULT_DIRECTORY}/${RESULT_PREFIX}-script.js"

for required_command in k6 curl jq; do
    if ! command -v "${required_command}" >/dev/null 2>&1; then
        echo "필수 명령어가 없습니다: ${required_command}" >&2
        exit 1
    fi
done

case "${TEST_PHASE}" in
    before|after)
        ;;
    *)
        echo "TEST_PHASE는 before 또는 after여야 합니다." >&2
        exit 1
        ;;
esac

case "${TEST_MODE}" in
    smoke|warmup|baseline)
        ;;
    *)
        echo "TEST_MODE는 smoke, warmup, baseline 중 선택하세요." >&2
        exit 1
        ;;
esac

case "${ENABLE_PROMETHEUS}" in
    true|false)
        ;;
    *)
        echo "ENABLE_PROMETHEUS는 true 또는 false여야 합니다." >&2
        exit 1
        ;;
esac

if ! [[ "${TEST_RUN}" =~ ^[A-Za-z0-9_-]+$ ]]; then
    echo "TEST_RUN에는 영문·숫자·밑줄·하이픈만 사용하세요." >&2
    exit 1
fi

if ! [[ "${BASE_URL}" =~ ^http://(localhost|127\.0\.0\.1)(:[0-9]+)?$ ]]; then
    echo "이번 테스트는 로컬 HTTP 서버에서만 실행합니다." >&2
    exit 1
fi

if [[ ! -f "${K6_SCRIPT}" ]]; then
    echo "k6 파일을 찾을 수 없습니다: ${K6_SCRIPT}" >&2
    exit 1
fi

for result_file in \
    "${SUMMARY_FILE}" \
    "${ENVIRONMENT_FILE}" \
    "${SCRIPT_COPY}"; do

    if [[ -e "${result_file}" ]]; then
        echo "기존 결과를 덮어쓰지 않습니다: ${result_file}" >&2
        echo "재실행하려면 다른 TEST_RUN을 지정하세요." >&2
        exit 1
    fi
done

curl -fsS \
    --connect-timeout 5 \
    --max-time 15 \
    "${BASE_URL}/actuator/health" \
    | jq -e '.status == "UP"' >/dev/null

K6_OUTPUT_ARGUMENTS=()

if [[ "${ENABLE_PROMETHEUS}" == "true" ]]; then
    curl -fsS \
        --connect-timeout 5 \
        --max-time 15 \
        'http://localhost:9090/-/ready' >/dev/null

    K6_OUTPUT_ARGUMENTS+=(--out experimental-prometheus-rw)
fi

mkdir -p "${RESULT_DIRECTORY}"

# 실행 당시의 k6 코드를 결과 옆에 보관한다.
cp "${K6_SCRIPT}" "${SCRIPT_COPY}"

{
    date -u '+started_at_utc=%Y-%m-%dT%H:%M:%SZ'
    k6 version
    printf 'base_url=%s\n' "${BASE_URL}"
    printf 'query_case=full-filter-latest\n'
    printf 'test_phase=%s\n' "${TEST_PHASE}"
    printf 'test_mode=%s\n' "${TEST_MODE}"
    printf 'test_run=%s\n' "${TEST_RUN}"
    printf 'prometheus_enabled=%s\n' "${ENABLE_PROMETHEUS}"
} > "${ENVIRONMENT_FILE}"

TEST_ID="filter-latest-20261125-${TEST_PHASE}-${TEST_MODE}-${TEST_RUN}"

echo "측정 단계: ${TEST_PHASE}"
echo "실행 모드: ${TEST_MODE}"
echo "실행 회차: ${TEST_RUN}"
echo "결과 파일: ${SUMMARY_FILE}"

set +e

BASE_URL="${BASE_URL}" \
TEST_PHASE="${TEST_PHASE}" \
TEST_MODE="${TEST_MODE}" \
TEST_RUN="${TEST_RUN}" \
K6_PROMETHEUS_RW_SERVER_URL="http://localhost:9090/api/v1/write" \
K6_PROMETHEUS_RW_TREND_STATS="p(90),p(95),p(99),min,max,avg" \
k6 run \
    "${K6_OUTPUT_ARGUMENTS[@]}" \
    --tag "testid=${TEST_ID}" \
    --summary-export="${SUMMARY_FILE}" \
    "${K6_SCRIPT}"

K6_EXIT_CODE=$?

set -e

{
    date -u '+finished_at_utc=%Y-%m-%dT%H:%M:%SZ'
    printf 'k6_exit_code=%s\n' "${K6_EXIT_CODE}"
} >> "${ENVIRONMENT_FILE}"

echo "k6 종료 코드: ${K6_EXIT_CODE}"
echo "JSON 결과: ${SUMMARY_FILE}"
echo "실행 기록: ${ENVIRONMENT_FILE}"
echo "스크립트 사본: ${SCRIPT_COPY}"

exit "${K6_EXIT_CODE}"