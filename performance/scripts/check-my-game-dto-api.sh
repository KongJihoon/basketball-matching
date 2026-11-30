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

RESULT_DIRECTORY="${PROJECT_ROOT}/performance/results/my-game-list-dto-projection/api"

# ============================================================
# 2. 필요한 명령어 확인
# ============================================================

for required_command in curl jq; do
    if ! command -v "${required_command}" >/dev/null 2>&1; then
        echo "필수 명령어가 없습니다: ${required_command}" >&2
        exit 1
    fi
done

# ============================================================
# 3. 임시 쿠키 파일·결과 폴더 준비
# ============================================================

MY_GAME_COOKIE_FILE="$(mktemp)"

# 스크립트가 끝나면 이 스크립트가 만든 임시 쿠키 파일 삭제
trap 'rm -f "${MY_GAME_COOKIE_FILE}"' EXIT

mkdir -p "${RESULT_DIRECTORY}"

# ============================================================
# 4. CSRF 토큰과 쿠키 받기
# ============================================================

echo "[1/4] CSRF 토큰 조회"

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

# ============================================================
# 5. 같은 쿠키와 CSRF 헤더로 로그인
# ============================================================

echo "[2/4] 테스트 사용자 로그인"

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

# ============================================================
# 6. 예정·지난 경기 조회 및 응답 검증
# ============================================================

for endpoint in upcoming completed; do
    response_file="${RESULT_DIRECTORY}/${endpoint}-response.json"

    if [[ "${endpoint}" == "upcoming" ]]; then
        echo "[3/4] 내 예정 경기 조회"
    else
        echo "[4/4] 내 지난 경기 조회"
    fi

    http_status="$(
        curl -sS \
            --connect-timeout 5 \
            --max-time 15 \
            -H "Authorization: Bearer ${access_token}" \
            -H 'Accept: application/json' \
            -o "${response_file}" \
            -w '%{http_code}' \
            "${BASE_URL}/api/v1/mypage/games/${endpoint}?page=0&size=100"
    )"

    if [[ "${http_status}" != "200" ]]; then
        echo "${endpoint} 조회 실패: HTTP ${http_status}" >&2
        echo "응답 파일: ${response_file}" >&2
        exit 1
    fi

    # 두 API에 공통으로 존재하는 페이지 정보·경기 필드 검증
    if ! jq -e '
        .data as $page
        | ($page.number == 0)
          and ($page.size == 100)
          and ($page.numberOfElements == 100)
          and ($page.totalElements == 100)
          and ($page.totalPages == 1)
          and (($page.content | length) == 100)
          and all(
              $page.content[];
              (.creator == false)
              and (.headCount == 6)
              and (.participantCount == 2)
              and (.matchFormat == "THREE_ON_THREE")
              and (.matchGenderType == "MIXED")
          )
    ' "${response_file}" >/dev/null; then
        echo "${endpoint} 응답 검증 실패" >&2
        echo "응답 파일: ${response_file}" >&2
        exit 1
    fi

    # 예정 경기에는 gameStatus가 있으며 모두 RECRUITING
    if [[ "${endpoint}" == "upcoming" ]]; then
        if ! jq -e '
            all(.data.content[]; .gameStatus == "RECRUITING")
        ' "${response_file}" >/dev/null; then
            echo "예정 경기 모집 상태 검증 실패" >&2
            exit 1
        fi

    # 지난 경기 DTO에는 gameStatus 필드가 없음
    else
        if ! jq -e '
            all(.data.content[]; (has("gameStatus") | not))
        ' "${response_file}" >/dev/null; then
            echo "지난 경기 응답 필드 검증 실패" >&2
            exit 1
        fi
    fi

    echo "${endpoint}: HTTP 200, 응답 검증 통과"

    # 전체 응답은 파일에 저장하고, 터미널에는 요약만 출력
    jq '{
        numberOfElements: .data.numberOfElements,
        totalElements: .data.totalElements,
        totalPages: .data.totalPages,
        firstGame: .data.content[0]
    }' "${response_file}"
done

echo "전체 API 확인 완료"
echo "응답 저장 경로: ${RESULT_DIRECTORY}"