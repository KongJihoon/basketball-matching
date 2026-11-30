# 내 경기 목록: Fetch Join과 DTO 프로젝션 비교

## 1. 목적과 결론

내 예정·지난 경기 목록은 먼저 `ParticipantGameEntity → GameEntity`의 N+1을 Fetch Join으로 제거했다. 이번에는 해당 읽기 전용 조회를 DTO 프로젝션으로 전환하고, 응답 계약·쿼리 수·부하 처리 결과를 기존 Fetch Join 기록과 비교했다.

**두 방식 모두 MVC 측정 구간의 SELECT 3회를 유지했다. DTO 프로젝션은 목록의 참가·경기 엔티티를 적재하지 않고 필요한 필드만 조회하도록 바뀌었으며, 200 RPS까지 증가시키는 부하에서 오류와 요청 누락 없이 처리했다. 모든 응답시간 지표가 개선된 것은 아니다.**

| 단계 | 조회 방식 | MVC 구간 SELECT: 페이지 100건 |
|---|---|---:|
| 최초 기준선 | 참가 엔티티 조회 후 경기 지연 로딩 | 103 |
| 1차 개선 | 참가·경기 Fetch Join 후 DTO 변환 | 3 |
| 이번 변경 | 일반 Join과 스칼라 DTO 프로젝션 | 3 |

`103 → 3`은 기존 Fetch Join 적용 단계의 성과다. 이번 전환의 성과는 쿼리 수 상수와 응답 정확성을 유지하면서 조회 컬럼과 결과 객체의 범위를 응답 목적에 맞춘 것이다.

- [최초 N+1 기준선](../my-game-list-n-plus-one/before/README.md)
- [Fetch Join 적용 당시 결과](../my-game-list-n-plus-one/after/README.md)
- [조회 전략과 트레이드오프 ADR](../../../docs/adr/performance/n-plus-one-loading-strategy.md)

## 2. 구현 변경과 쿼리 비교

대상 API는 다음 두 개다. k6 부하는 **예정 경기 API만** 측정했고, 지난 경기 API는 응답·쿼리 수 검증에 포함했다.

```http
GET /api/v1/mypage/games/upcoming?page=0&size=100
GET /api/v1/mypage/games/completed?page=0&size=100
```

구현은 [GameQueryRepository](../../../src/main/java/com/example/basketballmatching/game/repository/query/GameQueryRepository.java)와 [MyGameService](../../../src/main/java/com/example/basketballmatching/game/service/MyGameService.java)를 기준으로 확인했다.

| 항목 | Fetch Join | DTO 프로젝션 |
|---|---|---|
| Repository 반환값 | `Page<ParticipantGameEntity>` | `Page<MyUpcomingGameResponse>` / `Page<MyCompletedGameResponse>` |
| content 조회 | `selectFrom(participation)` + 경기 `fetchJoin()` | `Projections.constructor(...)` + 일반 경기 Join |
| SELECT 항목 | 참가·경기 엔티티를 구성하는 컬럼 | 예정 13개 / 지난 12개 스칼라 표현식 |
| 생성자 여부 | DTO 변환 시 생성자 ID 비교 | `game.userEntity.userId.eq(userId)`를 SELECT에 포함 |
| 결과 객체 | 참가·경기 엔티티 조회 후 DTO 생성 | 응답 DTO 직접 생성 |
| Service의 `Page.map(fromEntity)` | 사용 | 제거 |
| COUNT | 일반 Join과 동일 조회 조건 | 기존 유지 |
| 변경 감지에 사용할 목록 엔티티 | 제공 | 제공하지 않음 |

예정 경기의 SELECT 항목은 `gameId`, `title`, `placeName`, `address`, `cityName`, `matchFormat`, `matchGenderType`, `startDateTime`, `endDateTime`, `headCount`, `participantCount`, `gameStatus`, 생성자 여부다. 지난 경기는 `gameStatus`를 제외한다. 엔티티 자체를 DTO 인자로 넘기지 않는다.

공통 필터는 조회 사용자의 `ACCEPT` 참가 기록과 삭제되지 않은 경기다. 예정은 `endDateTime > now`, 지난은 `endDateTime <= now`를 유지했다. 예정은 시작 시각·참가 ID 오름차순, 지난은 종료 시각·참가 ID 내림차순이며, DB `offset/limit`와 별도 COUNT를 유지했다.

DTO record의 기존 `fromEntity()` 메서드는 남아 있지만 두 목록 Service 경로에서는 호출하지 않는다. 트랜잭션과 JPA 자체를 제거한 것은 아니며, `@Transactional(readOnly = true)`도 유지한다.

## 3. 쿼리 수의 측정 범위

`QueryCountInterceptor.preHandle()`에서 컨텍스트를 만들고 `afterCompletion()`에서 기록한다. 따라서 `app.query.per_request`와 아래 CSV의 **3회는 인증 필터 이후 MVC 구간**을 뜻한다.

```text
현재 Bearer 인증 요청
  인증 필터: 활성 블랙리스트 확인 SELECT 1회
  인증 사용자 조회 SELECT 1회
  ── MVC 측정 시작 ──
  Service 사용자 유효성 확인 SELECT 1회
  DTO 목록 SELECT 1회
  페이지 COUNT SELECT 1회
  ── MVC 측정 종료: SELECT 3회 ──
```

현재 코드와 확인한 SQL 로그의 일반적인 정상 인증 경로는 전체 SELECT 5회다. 인증 필터의 Redis 접근은 SQL 수에 포함하지 않는다. Repository만 직접 호출하는 통합 테스트는 사용자 검증·인증을 거치지 않으므로 SELECT 2회를 기대한다.

| 측정 범위 | SELECT | 근거 |
|---|---:|---|
| Repository 직접 조회 | 2 | content + COUNT |
| 인증 필터 이후 MVC | 3 | 사용자 검증 + content + COUNT |
| 현재 정상 Bearer HTTP 요청 전체 | 5 | 인증 단계 2회 + MVC 3회 |

기존 Fetch Join의 `3회`도 MVC 메트릭 기준으로 비교한다. 과거 인증 코드까지 동일했다고 가정하거나, 그 값을 전체 HTTP 요청의 SQL 총수로 표현하지 않는다. k6의 HTTP 응답시간에는 인증 필터 처리 시간도 포함된다.

## 4. 데이터와 실행 환경

| 항목 | 이번 측정 |
|---|---|
| 측정일 | 2026-11-22, Asia/Seoul |
| 구성 | 로컬 Spring Boot + Docker MySQL·Redis·Prometheus·Grafana |
| Spring Profile | `local,performance` |
| 프로젝트 Java / Spring Boot / QueryDSL 설정 | 17 / 3.2.5 / 5.0.0 Jakarta |
| 이번 k6 실행 버전 | `v2.1.0 (commit/devel, go1.26.4, darwin/arm64)` |
| 데이터 | 사용자 2명, 경기 200건, 참가 기록 400건 |
| 조회 사용자 | 예정 100건, 지난 100건, 경기별 참가 인원 2명 |
| 본 테스트 페이지 | `page=0`, `size=100` |
| SQL·바인딩 로그 | 부하 측정 시 OFF |
| 부하 외 조건 | React 개발 서버와 관련 브라우저 탭 종료, Spring 서버 유지 |
| 정량 근거 | `endpoint:my-game-list-upcoming`으로 한정한 k6 summary JSON |

기존 테스트와 같은 규모·관계·제목 규칙의 데이터를 재구성했다. 예정·지난 날짜는 실행일 기준으로 배치했으므로 과거 데이터와 절대 날짜·ID가 완전히 동일한 것은 아니다. MySQL ID가 연속하지 않아도 건수·관계 검증으로 판정했다.

Fetch Join은 저장된 과거 결과를 재사용했고 이번에 재측정하지 않았다. 데이터 규모와 부하 프로필을 맞췄지만 측정 시점, 워밍업 상태, 인증 코드, 도구 버전과 호스트의 다른 작업까지 모두 통제한 동시 A/B 실험은 아니다. 작은 수치 차이를 DTO 전환만의 인과 효과로 단정하지 않는다.

### 부하 프로필

`ramping-arrival-rate`는 각 단계의 목표 요청률까지 점진적으로 증가·감소시킨다. 200 RPS를 1분간 고정 유지하는 테스트가 아니다.

| 모드 | 요청률과 구간 | VU 사전 할당 / 최대 |
|---|---|---:|
| Smoke | 1 RPS, 10초 | 2 / 10 |
| Warmup | 10 RPS, 1분 | 100 / 300 |
| Baseline | 5 유지 30초 → 10까지 30초 → 20까지 1분 → 30까지 1분 → 0까지 15초 | 100 / 300 |
| Stress | 30 유지 30초 → 50까지 30초 → 100까지 1분 → 150까지 1분 → 200까지 1분 → 0까지 15초 | 100 / 500 |

이번 실행은 Smoke → Warmup → Baseline 3회 → Stress 1회 순서다. 워밍업 600회는 비교 통계에 합치지 않는다. 기존 Fetch Join 스크립트와 Baseline·Stress 프로필은 동일하다.

## 5. 기능·쿼리 수 검증

### API 응답

사용자가 실행한 확인 스크립트에서 두 API 모두 HTTP 200, 반환 100건, 전체 100건, 총 페이지 1을 확인했다. 예정은 `gameStatus`를 포함하고 지난은 포함하지 않는 기존 응답 형태를 유지했다.

- [예정 경기 응답 JSON](./api/upcoming-response.json)
- [지난 경기 응답 JSON](./api/completed-response.json)
- [API 확인 스크립트](../../scripts/check-my-game-dto-api.sh)

### 페이지 크기별 SELECT

| API | 페이지 크기 | 반환 항목 | Fetch Join MVC SELECT | DTO MVC SELECT | DTO 판정 |
|---|---:|---:|---:|---:|---|
| 예정 | 1 | 1 | 3 | 3 | PASS |
| 예정 | 10 | 10 | 3 | 3 | PASS |
| 예정 | 20 | 20 | 3 | 3 | PASS |
| 예정 | 100 | 100 | 3 | 3 | PASS |
| 지난 | 1 | 1 | 3 | 3 | PASS |
| 지난 | 10 | 10 | 3 | 3 | PASS |
| 지난 | 20 | 20 | 3 | 3 | PASS |
| 지난 | 100 | 100 | 3 | 3 | PASS |

DTO 측정 CSV는 각 조건 HTTP 200, 메트릭 샘플 증가 1회, SELECT 3회로 8개 조건 모두 통과했다.

- [DTO 쿼리 수 CSV](./query-count-by-page-size.csv)
- [Fetch Join 쿼리 수 CSV](../my-game-list-n-plus-one/after/query-count-by-page-size.csv)
- [쿼리 수 확인 스크립트](../../scripts/run-my-game-dto-query-count.sh)

### 통합 테스트

[MyGameProjectionIntegrationTest](../../../src/test/java/com/example/basketballmatching/game/repository/query/MyGameProjectionIntegrationTest.java)는 다음을 검증한다.

- 예정·지난 DTO의 전체 필드와 생성자 여부 매핑: 일반 테스트 2개.
- 크기 1·10·20·100별 예정·지난 조회: 파라미터 테스트 1개, 실행 4회.
- `flush/clear` 후 각 Repository 호출의 content·COUNT SELECT 2회.
- 조회 후 Hibernate Session의 관리 엔티티 수 0.

이 테스트는 실행 사례 총 6개이며, 사용자가 전체 통과를 공유했다. 문서 정리 과정에서 테스트를 재실행하지 않았다. 경계 시각, 빈 페이지, 잘못된 권한 등 모든 정책을 포괄하는 테스트라는 의미는 아니다. 관리 엔티티 0 검증은 컨텍스트를 비운 Repository 직접 호출 범위이며 인증을 포함한 요청 전체에 적용하지 않는다.

## 6. 기준선 3회 결과

단위는 ms다. 대표값은 각 지표의 회차별 값 3개 중 중앙값이며, 8,999개 요청을 합친 분포의 percentile이 아니다.

| 회차 | 평균 | 응답 중앙값 | p90 | p95 | p99 | 최대 | 완료 | HTTP 오류 | 누락 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Run 1 | 19.04 | 18.43 | 25.64 | 27.74 | 32.68 | 130.04 | 3,000 | 0 | 0 |
| Run 2 | 18.47 | 17.39 | 26.04 | 29.71 | 35.76 | 128.44 | 2,999 | 0 | 0 |
| Run 3 | 19.71 | 19.22 | 26.46 | 28.46 | 33.55 | 75.53 | 3,000 | 0 | 0 |
| 3회 중앙값 | **19.04** | **18.43** | **26.04** | **28.46** | **33.55** | **128.44** | **3,000** | **0** | **0** |

모든 회차에서 HTTP 오류율 0%, 페이지 크기·Check 성공률 100%, 서버 오류·예상 밖 응답·`dropped_iterations` 0, 실행 종료 코드 0을 확인했다. 실행 경계의 완료 건수 1건 차이는 HTTP 실패나 dropped iteration으로 기록되지 않았다.

### 기존 Fetch Join과 비교

| 지표별 3회 중앙값 | Fetch Join | DTO | 관측 |
|---|---:|---:|---|
| 평균 | 18.80 | 19.04 | DTO가 소폭 높음 |
| p95 | 30.47 | 28.46 | DTO가 낮음 |
| p99 | 36.83 | 33.55 | DTO가 낮음 |
| 최대 응답시간 | 85.19 | 128.44 | DTO가 높음 |

평균은 비슷하고 기준선 상위 지연시간은 낮게 측정됐지만 최대값은 높았다. 이 결과를 일괄적인 성능 향상으로 표현하지 않는다.

## 7. 스트레스 1회 결과

단위는 ms다. 기존과 이번 모두 30 RPS에서 시작해 200 RPS까지 증가한 뒤 종료하는 4분 15초 프로필이다.

| 항목 | Fetch Join | DTO |
|---|---:|---:|
| 완료 요청 | 26,100 | 26,100 |
| 평균 | 8.42 | 6.91 |
| 응답 중앙값 | 7.29 | 5.36 |
| p90 | 12.36 | 11.69 |
| p95 | 14.70 | 14.83 |
| p99 | 18.45 | 20.07 |
| 최대 | 100.79 | 62.96 |
| HTTP 오류율 | 0% | 0% |
| Check·페이지 크기 검증 성공률 | 100% | 100% |
| 서버 오류 / 예상 밖 응답 | 0 / 0 | 0 / 0 |
| dropped iteration | 0 | 0 |

이번에는 평균이 낮아졌으나 p95는 비슷하고 p99는 높아졌다. 단일 회차 결과로 DTO가 더 빠르거나 수용량이 더 크다고 결론 내리지 않는다. **관측된 결론은 두 방식 모두 이번 200 RPS 상한의 증가 부하를 오류·누락 없이 처리했다는 것**이다. 더 높은 최대 처리 한계나 장시간 안정성은 측정하지 않았다.

스트레스 평균이 기준선 평균보다 낮다는 사실도 부하 증가가 응답시간을 줄였다는 뜻은 아니다. 실행 순서에 따른 JIT·DB 버퍼 등 워밍업과 호스트 상태의 영향을 분리 측정하지 않았다.

## 8. Grafana 증빙과 실행 시각

시각은 KST이며 원본 환경 기록의 UTC를 +9시간 변환했다. 환경 기록에는 인증 준비 시간이 포함된다.

| 실행 | 시작 | 종료 | JSON | 실행 환경 기록 |
|---|---|---|---|---|
| Smoke | 18:31:38 | 18:31:49 | [JSON](./k6/smoke-summary.json) | [환경](./k6/smoke-summary-environment.txt) |
| Warmup | 18:33:14 | 18:34:14 | [JSON](./k6/warmup-summary.json) | [환경](./k6/warmup-summary-environment.txt) |
| Baseline 1 | 18:35:27 | 18:38:42 | [JSON](./k6/run-01-summary.json) | [환경](./k6/run-01-summary-environment.txt) |
| Baseline 2 | 18:51:19 | 18:54:34 | [JSON](./k6/run-02-summary.json) | [환경](./k6/run-02-summary-environment.txt) |
| Baseline 3 | 19:00:11 | 19:03:27 | [JSON](./k6/run-03-summary.json) | [환경](./k6/run-03-summary-environment.txt) |
| Stress 1 | 19:11:57 | 19:16:13 | [JSON](./k6/stress-run-01-summary.json) | [환경](./k6/stress-run-01-summary-environment.txt) |

| 실행 | 쿼리 수 | HTTP·Checks | 부하 추이 | JVM·CPU | Hikari |
|---|---|---|---|---|---|
| Baseline 1 | [이미지](./grafana/run-01/dto-query-count-run-01.png) | [이미지](./grafana/run-01/dto-k6-http-checks-run-01.png) | [이미지](./grafana/run-01/dto-k6-load-profile-run-01.png) | [이미지](./grafana/run-01/dto-jvm-cpu-run-01.png) | [이미지](./grafana/run-01/dto-hikari-run-01.png) |
| Baseline 2 | [이미지](./grafana/run-02/dto-query-count-run-02.png) | [이미지](./grafana/run-02/dto-k6-http-checks-run-02.png) | [이미지](./grafana/run-02/dto-k6-load-profile-run-02.png) | [이미지](./grafana/run-02/dto-jvm-cpu-run-02.png) | [이미지](./grafana/run-02/dto-hikari-run-02.png) |
| Baseline 3 | [이미지](./grafana/run-03/dto-query-count-run-03.png) | [이미지](./grafana/run-03/dto-k6-http-checks-run-03.png) | [이미지](./grafana/run-03/dto-k6-load-profile-run-03.png) | [이미지](./grafana/run-03/dto-jvm-cpu-run-03.png) | [이미지](./grafana/run-03/dto-hikari-run-03.png) |
| Stress 1 | [이미지](./grafana/stress-run-01/dto-query-count-run-01.png) | [이미지](./grafana/stress-run-01/dto-k6-http-checks-run-01.png) | [이미지](./grafana/stress-run-01/dto-k6-load-profile-run-01.png) | [이미지](./grafana/stress-run-01/dto-jvm-cpu-run-01.png) | [이미지](./grafana/stress-run-01/dto-hikari-run-01.png) |

### 스트레스 구간 관측

![DTO 프로젝션 스트레스 쿼리 수](./grafana/stress-run-01/dto-query-count-run-01.png)

MVC 구간의 평균 SELECT가 3회로 유지됐다. 우측 쿼리 수 percentile의 2.95·2.50은 히스토그램 추정치이므로 실제 SQL 실행 횟수로 해석하지 않는다.

![DTO 프로젝션 스트레스 부하 추이](./grafana/stress-run-01/dto-k6-load-profile-run-01.png)

요청률이 200 RPS 부근까지 증가하는 추이를 확인했다. 그래프의 VU는 수집 시점의 활동량으로, 사전 할당 VU 수나 동시 사용자 수를 그대로 뜻하지 않는다.

![DTO 프로젝션 스트레스 HikariCP](./grafana/stress-run-01/dto-hikari-run-01.png)

캡처 구간에서 Hikari Pending과 Connection Timeout Count는 0이었다. SQL 실행 사이에 발생한 짧은 대기는 scrape 시점의 Pending 그래프만으로 모두 배제할 수 없다.

![DTO 프로젝션 스트레스 JVM·CPU](./grafana/stress-run-01/dto-jvm-cpu-run-01.png)

캡처의 Process CPU 평균은 약 3.03%, System CPU 평균은 약 23.2%다. System CPU는 k6·DB 등을 포함한 호스트 지표이므로 Spring 프로세스 CPU와 구분한다. Heap Used 한 시점의 비율만으로 엔티티 할당량·메모리 감소율·GC 개선을 입증하지 않는다.

현재 HTTP 캡처 일부에는 `No data` 패널과 준비 요청만 보이는 표 1페이지가 포함되어 있다. 스트레스 및 기준선 2·3회차의 반복 GET 행은 캡처에 보이지 않는다. Checks·요청률 추세 증빙으로 사용하고, 응답시간 수치는 JSON으로 판정한다. 포트폴리오 이미지에는 동일 구간에서 반복 GET 행이 보이는 표 페이지를 추가 캡처하면 좋다. `No data`를 지연시간 0으로 해석하지 않는다.

## 9. 트레이드오프와 선택 이유

| 얻은 점 | 지불한 비용·제약 |
|---|---|
| 목록에 필요한 스칼라 필드만 조회 | 응답 필드 변경 시 SELECT·DTO 생성자 매핑을 함께 수정 |
| 목록 참가·경기 엔티티의 적재 회피 | 조회 결과로 도메인 메서드·변경 감지를 사용할 수 없음 |
| Service의 엔티티 → DTO 순회 제거 | Repository가 응답 DTO 타입을 직접 참조 |
| 지연 로딩 접근 없이 N+1 개선 유지 | `Projections.constructor`의 인자 순서·타입 오류는 런타임에 드러날 수 있어 매핑 테스트 필요 |

DTO 객체 생성·JDBC 결과 변환·JSON 직렬화는 여전히 필요하다. 기존 Fetch Join도 읽기 전용 트랜잭션이었으므로 일반 쓰기 트랜잭션과 같은 변경 감지 비용이 항상 발생했다고 가정하지 않는다. 이번에는 컬럼 수·관리 객체 범위를 제한한 구조와 동작을 확인했으며, 전송 바이트·객체 할당·GC 비용 감소율을 계측하지 않았다.

이번 목록은 응답용 읽기이며 조회 결과를 수정하지 않으므로 위 비용을 수용했다. 반면 `findActiveParticipantsByGameIds()`는 탈퇴·제재 후 참가 상태 변경에 사용하는 엔티티 조회다. 여기의 참가·경기·사용자 조회는 두 개의 ToOne Fetch Join이며, 단순히 목록이 DTO로 바뀌었다는 이유로 함께 전환하지 않았다.

QueryDSL은 조회를 구성하는 도구이고 DTO 프로젝션은 SELECT 결과 형태다. 이번에도 QueryDSL을 유지했다. 공개 경기 목록의 선택적 필터·정렬 조합은 QueryDSL 사용 근거지만, 조건이 고정된 내 경기 조회는 JPQL 생성자 조회로도 구현할 수 있다. DTO 프로젝션을 위해 QueryDSL이 필수인 것은 아니다.

OneToMany 자식 목록을 포함하는 조회는 이번 실험 범위에 없다. DTO 프로젝션이어도 일반 Join 결과에 자식 수만큼 행이 늘어나면 부모 페이지가 달라질 수 있다. 부모 페이지를 먼저 조회하고 해당 ID의 자식을 IN으로 일괄 조회·그룹화하는 방법과 배치 로딩 등의 선택 기준은 [ADR의 OneToMany 후속 설계](../../../docs/adr/performance/n-plus-one-loading-strategy.md#onetomany를-반환해야-하는-경우)에 기록했다. 해당 설계는 아직 구현·부하 검증하지 않았다.

## 10. 재현 자료와 판정

데이터가 준비되고 로컬 Spring Boot·MySQL·Redis·Prometheus·Grafana가 실행된 상태에서 프로젝트 루트의 터미널로 실행한다. `k6`, `curl`, `jq`가 필요하며, HTTP localhost에서 CSRF 쿠키를 사용하려면 이번 실행과 같이 `AUTH_COOKIE_SECURE=false`를 로컬 환경에 설정한다. 다음 명령은 결과 파일을 생성한다. 같은 모드·회차의 기존 k6 결과가 있으면 실행 스크립트가 덮어쓰기를 거부하므로 보관할 결과는 유지하고 다른 Baseline·Stress `TEST_RUN`을 지정한다. Smoke·Warmup은 고정 파일명을 사용하므로 기존 결과가 있다면 보관 후 재실행 여부를 정한다.

```bash
bash performance/scripts/check-my-game-dto-api.sh
bash performance/scripts/run-my-game-dto-query-count.sh
TEST_MODE=smoke bash performance/scripts/run-my-game-list-dto-test.sh
TEST_MODE=warmup bash performance/scripts/run-my-game-list-dto-test.sh
TEST_MODE=baseline TEST_RUN=run-01 bash performance/scripts/run-my-game-list-dto-test.sh
TEST_MODE=baseline TEST_RUN=run-02 bash performance/scripts/run-my-game-list-dto-test.sh
TEST_MODE=baseline TEST_RUN=run-03 bash performance/scripts/run-my-game-list-dto-test.sh
TEST_MODE=stress TEST_RUN=run-01 bash performance/scripts/run-my-game-list-dto-test.sh
```

- [k6 시나리오](../../k6/my-game-list-dto-projection-test.js)
- [실행·환경 기록·요약 저장 스크립트](../../scripts/run-my-game-list-dto-test.sh)

기존 호환용 `p95 < 5000ms` 임계값 통과를 실무 SLA 충족으로 표현하지 않는다. 비교에는 실제 JSON 지표를 사용했다. 이번 저장 JSON의 `thresholds` 불리언은 `false`가 임계값 위반 없음이며, HTTP 실패율은 `http_req_failed.value`로 확인했다.

| 판정 항목 | 결과 |
|---|---|
| 예정·지난 API 응답 및 페이지 크기 | PASS |
| 8개 페이지 크기 조건의 MVC SELECT 3회 | PASS |
| Repository SELECT 2회·관리 엔티티 0 회귀 검증 | 사용자 통과 보고, 작성된 테스트 확인 |
| 기준선 3회 오류·요청 누락 없음 | PASS |
| 200 RPS까지 증가 부하에서 오류·누락 없음 | PASS |
| Fetch Join보다 모든 응답시간 지표 개선 | 확인되지 않음 |
| 메모리·GC·네트워크 비용 감소율 | 미측정 |
| 장시간 안정성·실제 최대 처리 한계 | 미측정 |


