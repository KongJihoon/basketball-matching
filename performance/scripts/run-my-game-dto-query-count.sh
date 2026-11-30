#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# 1. 기본 설정
# ============================================================

BASE_URL="${BASE_URL:-http://localhost:8080}"
BASE_URL="${BASE_URL%/}"

TEST_EMAIL="${TEST_EMAIL:-perf-my-game-user@example.test}"
TEST_PASSWORD="${TEST_PASSWORD:-Perf@1234}"

SCRIPT_DIRECTORY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIRECTORY}/../.." && pwd)"

RESULT_DIRECTORY="${PROJECT_ROOT}/performance/results/my-game-list-dto-projection"
RESULT_FILE="${RESULT_DIRECTORY}/query-count-by-page-size.csv"

PAGE_SIZES=(1 10 20 100)
ENDPOINTS=(upcoming completed)

EXPECTED_SELECT_QUERIES=3

for required_command in curl jq awk; do
    if ! command -v "${required_command}" >/dev/null 2>&1; then
        echo "필수 명령어가 없습니다: ${required_command}" >&2
        exit 1
    fi
done

MY_GAME_TEMP_DIRECTORY="$(mktemp -d)"
MY_GAME_COOKIE_FILE="${MY_GAME_TEMP_DIRECTORY}/cookies.txt"
MY_GAME_RESPONSE_FILE="${MY_GAME_TEMP_DIRECTORY}/response.json"

trap 'rm -rf "${MY_GAME_TEMP_DIRECTORY}"' EXIT

mkdir -p "${RESULT_DIRECTORY}"

# ============================================================
# 2. 메트릭 읽기
#
# sum: 누적 SELECT 수
# count: 측정된 요청 표본 수
# ============================================================

read_metrics() {
    local endpoint_path="$1"
    local metrics_text

    metrics_text="$(
        curl -fsS \
            --connect-timeout 5 \
            --max-time 15 \
            "${BASE_URL}/actuator/prometheus"
    )"

    printf '%s\n' "${metrics_text}" \
        | awk -v endpoint_path="${endpoint_path}" '
            BEGIN {
                sum = 0
                count = 0
                sum_series = 0
                count_series = 0
            }

            index($0, "http_method=\"GET\"") > 0 && index($0, "path=\"" endpoint_path "\"") > 0 && index($0, "query_type=\"SELECT\"") > 0 {
                if (index($0, "app_query_per_request_queries_sum{") == 1) {
                    sum = $NF
                    sum_series++
                }

                if (index($0, "app_query_per_request_queries_count{") == 1) {
                    count = $NF
                    count_series++
                }
            }

            END {
                if (sum_series > 1 || count_series > 1) {
                    print "동일 조건의 메트릭 시리즈가 여러 개입니다." > "/dev/stderr"
                    exit 1
                }

                if (sum_series != count_series) {
                    print "메트릭 sum/count 구성이 일치하지 않습니다." > "/dev/stderr"
                    exit 1
                }

                printf "%.0f %.0f\n", sum, count
            }
        '
}

calculate_difference() {
    awk \
        -v after_value="$1" \
        -v before_value="$2" \
        'BEGIN { printf "%.0f", after_value - before_value }'
}

# ============================================================
# 3. 서버 상태 확인
# ============================================================

health_status="$(
    curl -fsS \
        --connect-timeout 5 \
        --max-time 15 \
        "${BASE_URL}/actuator/health" \
        | jq -er '.status'
)"

if [[ "${health_status}" != "UP" ]]; then
    echo "서버 상태가 UP이 아닙니다: ${health_status}" >&2
    exit 1
fi

# ============================================================
# 4. CSRF 토큰·쿠키 조회 후 로그인
# ============================================================

csrf_response="$(
    curl -fsS \
        --connect-timeout 5 \
        --max-time 15 \
        -c "${MY_GAME_COOKIE_FILE}" \
        "${BASE_URL}/api/v1/auth/csrf"
)"

csrf_header_name="$(
    printf '%s' "${csrf_response}" \
        | jq -er '.headerName | select(type == "string" and length > 0)'
)"

csrf_token="$(
    printf '%s' "${csrf_response}" \
        | jq -er '.token | select(type == "string" and length > 0)'
)"

login_payload="$(
    jq -nc \
        --arg email "${TEST_EMAIL}" \
        --arg password "${TEST_PASSWORD}" \
        '{email: $email, password: $password}'
)"

login_response="$(
    curl -fsS \
        --connect-timeout 5 \
        --max-time 15 \
        -X POST \
        -b "${MY_GAME_COOKIE_FILE}" \
        -H 'Content-Type: application/json' \
        -H "${csrf_header_name}: ${csrf_token}" \
        --data-binary "${login_payload}" \
        "${BASE_URL}/api/v1/auth/login"
)"

access_token="$(
    printf '%s' "${login_response}" \
        | jq -er '.data.accessToken | select(type == "string" and length > 0)'
)"

echo "로그인 성공: ${TEST_EMAIL}"
echo "측정 범위: 인증 필터 이후 MVC 구간"
echo "기대 SELECT 수: ${EXPECTED_SELECT_QUERIES}"

# ============================================================
# 5. CSV 준비
# ============================================================

printf '%s\n' \
    'endpoint,page_size,returned_elements,select_queries,expected_select_queries,http_status,metric_samples,verdict' \
    > "${RESULT_FILE}"

# ============================================================
# 6. 요청 전후 메트릭 차이 측정
# ============================================================

for endpoint in "${ENDPOINTS[@]}"; do
    endpoint_path="/api/v1/mypage/games/${endpoint}"

    for page_size in "${PAGE_SIZES[@]}"; do
        before_snapshot="$(read_metrics "${endpoint_path}")"
        read -r before_sum before_count <<< "${before_snapshot}"

        http_status="$(
            curl -sS \
                --connect-timeout 5 \
                --max-time 15 \
                -H "Authorization: Bearer ${access_token}" \
                -H 'Accept: application/json' \
                -o "${MY_GAME_RESPONSE_FILE}" \
                -w '%{http_code}' \
                "${BASE_URL}${endpoint_path}?page=0&size=${page_size}"
        )"

        if [[ "${http_status}" != "200" ]]; then
            echo "${endpoint}, size=${page_size}: HTTP ${http_status}" >&2
            exit 1
        fi

        returned_elements="$(
            jq -er '.data.numberOfElements' "${MY_GAME_RESPONSE_FILE}"
        )"

        total_elements="$(
            jq -er '.data.totalElements' "${MY_GAME_RESPONSE_FILE}"
        )"

        # 응답 수신과 afterCompletion 종료 시점의 차이를 고려해
        # 메트릭 반영을 최대 약 1초 기다린다.
        for attempt in {1..10}; do
            after_snapshot="$(read_metrics "${endpoint_path}")"
            read -r after_sum after_count <<< "${after_snapshot}"

            metric_samples="$(
                calculate_difference "${after_count}" "${before_count}"
            )"

            if [[ "${metric_samples}" != "0" ]]; then
                break
            fi

            sleep 0.1
        done

        select_queries="$(
            calculate_difference "${after_sum}" "${before_sum}"
        )"

        verdict="PASS"

        if [[ "${metric_samples}" != "1" ]]; then
            verdict="METRIC_SAMPLES_${metric_samples}"
        elif [[ "${returned_elements}" != "${page_size}" ]]; then
            verdict="UNEXPECTED_PAGE_SIZE"
        elif [[ "${total_elements}" != "100" ]]; then
            verdict="UNEXPECTED_TOTAL"
        elif [[ "${select_queries}" != "${EXPECTED_SELECT_QUERIES}" ]]; then
            verdict="UNEXPECTED_QUERY_COUNT"
        fi

        printf '%s,%s,%s,%s,%s,%s,%s,%s\n' \
            "${endpoint}" \
            "${page_size}" \
            "${returned_elements}" \
            "${select_queries}" \
            "${EXPECTED_SELECT_QUERIES}" \
            "${http_status}" \
            "${metric_samples}" \
            "${verdict}" \
            | tee -a "${RESULT_FILE}"

        if [[ "${verdict}" != "PASS" ]]; then
            echo "측정 실패: ${verdict}" >&2
            echo "다른 요청 유입·메트릭 설정·데이터를 확인하세요." >&2
            echo "중간 결과: ${RESULT_FILE}" >&2
            exit 1
        fi
    done
done

echo "8개 조건 모두 통과"
echo "결과 파일: ${RESULT_FILE}"