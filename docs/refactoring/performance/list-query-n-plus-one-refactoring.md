# 목록 조회 N+1 리팩터링

## 1. 개요

내 경기, 경기 참가자, 관리자 신고, 관리자 블랙리스트 목록의 Repository 조회와 DTO 변환 경로를 연결해 N+1 발생 위치를 확인했다.

조회 쿼리만으로는 문제가 보이지 않았지만, 트랜잭션 안에서 `Page.map()`이나 `stream()`으로 DTO를 만들 때 `LAZY` 연관관계의 일반 필드에 접근하면 항목별 추가 SELECT가 실행됐다. 각 조회에 필요한 단건 연관관계만 Fetch해 쿼리 수를 상수로 고정했다.

이 문서의 1차 개선은 Fetch Join·EntityGraph 적용 당시 기록이다. 2026-11-22 내 예정·지난 경기 조회는 DTO 프로젝션으로 후속 전환했으며, 현재 구현과 비교 검증은 11절에 기록한다.

---

## 2. 문제 탐지 방법

`QueryCountInterceptor`의 MVC `preHandle()`부터 `afterCompletion()`까지 Hibernate `StatementInspector`가 SQL 유형별 실행 횟수를 누적하고, Micrometer `DistributionSummary`로 요청 경로·HTTP 메서드·쿼리 유형 태그를 기록했다. 인증 필터에서 먼저 수행하는 SQL은 이 메트릭에 포함하지 않는다.

```text
인증 필터 처리 후 MVC preHandle
 → ThreadLocal 컨텍스트 생성
 → StatementInspector가 SELECT 횟수 누적
 → MVC afterCompletion
 → app.query.per_request 메트릭 기록
 → ThreadLocal 정리
```

페이지 크기를 1, 10, 20, 100으로 변경해 SELECT 횟수가 선형으로 증가하는지 확인했다. Grafana percentile은 히스토그램 보간값이므로, 정확한 쿼리 수 판정에는 요청 단위 측정값과 페이지 크기별 결과를 사용했다.

---

## 3. 내 경기 목록

`ParticipantGameEntity` 목록을 조회한 뒤 `MyUpcomingGameResponse`와 `MyCompletedGameResponse`를 만들며 `gameEntity`에 접근했다.

```text
개선 전: 사용자 검증 1 + 목록 1 + COUNT 1 + GameEntity N
개선 후: 사용자 검증 1 + Fetch Join 목록 1 + COUNT 1
```

1차 개선에서는 QueryDSL content 쿼리에 `ManyToOne` 연관관계를 Fetch Join했다. 아래 103 → 3과 Fetch Join 코드는 당시 단계의 기록이며, 현재 두 목록은 11절의 DTO 프로젝션을 사용한다. 쿼리 수는 MVC 측정 구간 기준이다.

```java
.selectFrom(participation)
.join(participation.gameEntity, game).fetchJoin()
```

| 페이지 크기 | 개선 전 | 개선 후 |
|---:|---:|---:|
| 1 | 4 | 3 |
| 10 | 13 | 3 |
| 20 | 23 | 3 |
| 100 | 103 | 3 |

세부 부하 결과는 [개선 전 기준선](../../../performance/results/my-game-list-n-plus-one/before/README.md)과 [개선 후 검증](../../../performance/results/my-game-list-n-plus-one/after/README.md)에 보관한다.

---

## 4. 경기 참가자 목록

`GameParticipantListResponse` 변환은 `ParticipantGameEntity.userEntity`의 닉네임과 포지션을 읽는다. 서로 다른 참가자로 구성한 페이지에서 항목별 사용자 SELECT가 발생했다.

```java
@EntityGraph(attributePaths = "userEntity")
Page<ParticipantGameEntity>
findByGameEntity_GameIdAndParticipantGameStatus(
        Long gameId,
        ParticipantGameStatus status,
        Pageable pageable
);
```

| 페이지 크기 | 개선 전 | 개선 후 |
|---:|---:|---:|
| 1 | 5 | 4 |
| 10 | 14 | 4 |
| 20 | 24 | 4 |

개선 후에는 페이지 크기와 관계없이 SELECT 4회를 유지했다.

---

## 5. 관리자 신고 목록

`ReportListResponse` 변환은 경기 제목, 신고자 닉네임, 신고 대상 닉네임을 읽는다. 따라서 `gameEntity`, `reportUser`, `targetUser` 세 개의 `LAZY` 연관관계가 목록 크기에 따라 추가 쿼리를 발생시킬 수 있었다.

```java
@EntityGraph(attributePaths = {
        "gameEntity",
        "reportUser",
        "targetUser"
})
Page<ReportEntity> findAllByReportStatusOrderByReportedDateTimeDesc(
        ReportStatus reportStatus,
        Pageable pageable
);
```

`reviewedBy`는 DTO에서 사용하지 않으므로 Fetch 대상에서 제외했다. 서로 다른 경기·신고자·대상자를 연결한 신고 20건을 조회했을 때 관리자 검증, 목록, COUNT로 SELECT 3회를 유지했다.

초기 적용 전 측정은 빈 페이지에서 수행돼 유효한 기준선으로 사용하지 않았다. 따라서 신고 목록은 실측 감소율을 제시하지 않고, DTO 접근 경로 분석과 개선 후 쿼리 수 고정 검증으로 범위를 한정한다.

---

## 6. 관리자 블랙리스트 목록

`BlackListResponse` 변환은 제재 대상 사용자의 이메일과 닉네임을 읽는다. 반면 `reportEntity`와 `bannedBy`는 식별자만 읽으므로 Fetch 범위에서 제외했다.

```java
@EntityGraph(attributePaths = "userEntity")
Page<BlackListEntity> findAllByExpiresAtAfterOrderByBannedDateTimeDesc(
        LocalDateTime now,
        Pageable pageable
);

@EntityGraph(attributePaths = "userEntity")
Page<BlackListEntity> findAllByExpiresAtLessThanEqualOrderByBannedDateTimeDesc(
        LocalDateTime now,
        Pageable pageable
);
```

| 항목 | 개선 전 | 개선 후 |
|---|---:|---:|
| 페이지 크기 | 20 | 20 |
| SELECT | 23 | 3 |
| 항목별 사용자 SELECT | 20 | 0 |

활성·만료 목록이 서로 다른 파생 쿼리를 사용하므로 두 메서드 모두 동일한 `EntityGraph`를 적용했다.

---

## 7. 페이지네이션과 Fetch 범위

이번 변경은 컬렉션 연관관계를 Fetch Join하지 않는다. 목록의 기준 엔티티에서 단건으로 참조하는 `ToOne` 연관관계만 함께 조회하므로 다음 특성을 유지한다.

- 본문 결과 행이 연관 엔티티 수만큼 증가하지 않는다.
- DB에서 `offset`과 `limit`를 적용하는 기존 페이지네이션을 유지한다.
- COUNT 쿼리에 불필요한 Fetch Join을 추가하지 않는다.
- 엔티티의 전역 FetchType은 `LAZY`로 유지한다.

---

## 8. 검증 결과

| 대상 목록 | 개선 전 | 개선 후 | 판정 |
|---|---:|---:|---|
| 내 예정·지난 경기 100건 | 103 | 3 | N+1 제거 |
| 경기 참가자 20건 | 24 | 4 | N+1 제거 |
| 관리자 신고 20건 | 유효한 기준선 미확보 | 3 | 잠재 N+1 방지 |
| 관리자 블랙리스트 20건 | 23 | 3 | N+1 제거 |

경기 참가자와 블랙리스트는 페이지 항목 수만큼 추가되던 SELECT가 0회로 줄었다. 내 경기 목록은 요청당 SELECT가 103회에서 3회로 줄었고, 최대 200 RPS 스트레스 구간의 dropped iteration 4,445건이 0건으로 감소했다.

---

## 9. 트레이드오프와 후속 과제

`EntityGraph`는 파생 쿼리를 유지하면서 N+1을 제거할 수 있지만 응답 필드가 변경되면 Fetch 범위와 DTO 접근 경로를 함께 재검토해야 한다. 연관관계를 과도하게 포함하면 JOIN 행 크기와 DB·네트워크 전송량이 늘어날 수 있다.

후속 과제의 진행 상태는 다음과 같다.

1. 내 경기의 페이지 크기별 SELECT와 엔티티 미적재 통합 테스트를 추가했다. 다른 목록의 회귀 테스트 확대는 후속 과제다.
2. 내 예정·지난 경기의 DTO 프로젝션 전환과 Fetch Join 기록 비교를 완료했다. 세부 내용은 11절과 별도 성능 문서에 기록한다.
3. 컬렉션 Fetch Join이 필요해지면 2단계 ID 조회, Batch Fetch 또는 쿼리 분리를 먼저 검토한다.
4. 신고 목록은 적용 전 유효 기준선을 추가로 확보해 실측 감소폭을 보완한다.

---

## 10. 성과

- 목록 DTO의 연관관계 접근 경로를 기준으로 Fetch 범위를 최소화했다.
- 경기 참가자 20건의 SELECT를 24회에서 4회로 줄였다.
- 블랙리스트 20건의 SELECT를 23회에서 3회로 줄였다.
- 신고 20건 조회에서 세 개의 필요한 연관관계를 함께 조회하고 SELECT 3회를 유지했다.
- 페이지네이션과 전역 `LAZY` 정책을 유지하면서 조회 메서드별 N+1을 제거했다.
- 내 경기 목록의 기존 스트레스 테스트에서 200 RPS 처리와 dropped iteration 0건을 확인했다.

로딩 전략 선택 근거는 [조회 목적별 전략 ADR](../../adr/performance/n-plus-one-loading-strategy.md)에 별도로 기록한다.

---

## 11. 후속 개선: 내 경기 DTO 프로젝션

### 구현 변경

- `GameQueryRepository`의 예정·지난 경기 반환 타입을 각각 응답 DTO의 Page로 변경했다.
- `Projections.constructor()`로 예정 13개·지난 12개 스칼라 표현식을 선택하고 일반 경기 Join을 사용했다.
- 생성자 여부를 조회식에서 계산하고, `MyGameService`의 엔티티 → DTO `Page.map()`을 제거했다.
- ACCEPT·삭제·종료 시각 조건, 정렬, DB 페이지네이션, COUNT와 읽기 전용 트랜잭션을 유지했다.
- DTO의 기존 `fromEntity()`는 남아 있지만 두 목록 경로에서는 사용하지 않는다.
- 탈퇴·제재 처리의 `findActiveParticipantsByGameIds()`는 상태 변경에 엔티티가 필요하므로 전환하지 않았다.

### 검증과 결과

예정·지난 API의 페이지 크기 1·10·20·100에서 MVC SELECT 3회가 유지됐다. Repository 직접 호출 테스트는 content·COUNT 2회와 `flush/clear` 후 관리 엔티티 수 0을 검증한다. 전체 필드·생성자 여부 테스트 2개와 파라미터 크기 테스트 4개 실행에 대해 사용자가 전체 통과를 확인했다.

| 지표 | 기존 Fetch Join | DTO 프로젝션 |
|---|---:|---:|
| 기준선 평균의 3회 중앙값 | 18.80ms | 19.04ms |
| 기준선 p95의 3회 중앙값 | 30.47ms | 28.46ms |
| 기준선 p99의 3회 중앙값 | 36.83ms | 33.55ms |
| 스트레스 평균 | 8.42ms | 6.91ms |
| 스트레스 p95 | 14.70ms | 14.83ms |
| 스트레스 p99 | 18.45ms | 20.07ms |
| 스트레스 완료 / 누락 | 26,100 / 0 | 26,100 / 0 |

두 방식 모두 200 RPS까지 증가시키는 부하를 오류 없이 처리했다. DTO의 기준선 평균과 스트레스 p99는 더 높게 측정됐으므로 모든 지표의 속도 향상을 주장하지 않는다. 기존 Fetch Join을 재측정한 동시 A/B 실험이 아니라 과거 기록 비교라는 제약도 있다.

### 선택의 의미

N+1 제거는 1차 Fetch Join 단계의 성과다. 이번에는 그 효과를 유지하면서 읽기 전용 응답의 컬럼·객체 적재 범위를 제한했다. 대신 Repository의 응답 DTO 의존과 생성자 매핑의 유지보수 비용을 수용했다. 메모리·GC·전송 바이트의 감소율은 측정하지 않았다.

현재 조회는 ManyToOne이며, 부모·자식 목록을 함께 반환하는 OneToMany 최적화를 구현한 것은 아니다. 부모 페이징 후 자식 IN 일괄 조회 등의 후속 설계는 ADR에 구분했다.

- [DTO 프로젝션 성능 비교·쿼리 구성·증빙·포트폴리오 정리](../../../performance/results/my-game-list-dto-projection/README.md)
- [QueryDSL 역할·트레이드오프·OneToMany 설계 기준](../../adr/performance/n-plus-one-loading-strategy.md)
