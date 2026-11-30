package com.example.basketballmatching.game.repository.query;

import com.example.basketballmatching.game.domain.GameEntity;
import com.example.basketballmatching.game.domain.ParticipantGameEntity;
import com.example.basketballmatching.game.dto.response.MyCompletedGameResponse;
import com.example.basketballmatching.game.dto.response.MyUpcomingGameResponse;
import com.example.basketballmatching.game.repository.GameRepository;
import com.example.basketballmatching.game.repository.ParticipantGameRepository;
import com.example.basketballmatching.game.type.ParticipantGameStatus;
import com.example.basketballmatching.global.monitoring.query.QueryRequestContext;
import com.example.basketballmatching.global.monitoring.query.QueryRequestContextHolder;
import com.example.basketballmatching.global.monitoring.query.QueryType;
import com.example.basketballmatching.support.IntegrationTest;
import com.example.basketballmatching.user.domain.UserEntity;
import com.example.basketballmatching.user.repository.UserRepository;
import com.example.basketballmatching.user.type.GenderType;
import com.example.basketballmatching.user.type.Position;
import jakarta.persistence.EntityManager;
import org.hibernate.Session;
import org.junit.jupiter.api.Assertions;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.data.domain.Page;
import org.springframework.data.domain.PageRequest;
import org.springframework.test.context.TestPropertySource;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.servlet.View;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.util.List;
import java.util.function.Supplier;

import static com.example.basketballmatching.game.type.CityName.SEOUL;
import static com.example.basketballmatching.game.type.FieldStatus.INDOOR;
import static com.example.basketballmatching.game.type.GameStatus.RECRUITING;
import static com.example.basketballmatching.game.type.MatchFormat.THREE_ON_THREE;
import static com.example.basketballmatching.game.type.MatchGenderType.MIXED;
import static com.example.basketballmatching.game.type.ParticipantGameStatus.ACCEPT;
import static org.junit.jupiter.api.Assertions.*;

@IntegrationTest
@Transactional
@TestPropertySource(properties = {
        "spring.jpa.properties.hibernate.session_factory.statement_inspector="
                + "com.example.basketballmatching.global.monitoring.query.QueryCountInspector"
})
@DisplayName("내 경기 DTO 프로젝션 통합 테스트")
class MyGameProjectionIntegrationTest {

    private static final LocalDateTime NOW = LocalDateTime.of(2030, 6, 15, 12, 0);

    @Autowired
    private GameQueryRepository gameQueryRepository;

    @Autowired
    private GameRepository gameRepository;

    @Autowired
    private ParticipantGameRepository participantGameRepository;

    @Autowired
    private UserRepository userRepository;

    @Autowired
    private EntityManager entityManager;

    private UserEntity viewer;

    private UserEntity otherCreator;
    private int gameSequence;
    @Autowired
    private View view;

    @BeforeEach
    void setUp() {
        viewer = saveUser("viewer");
        otherCreator = saveUser("otherCreator");
        gameSequence = 0;
    }

    @Test
    @DisplayName("예정 경기의 전체 필드와 생성자 여부를 정확히 매핑")
    void upcoming_mapsAllFieldsAndCreator() {
        // given

        LocalDateTime otherStart = NOW.plusDays(2);
        LocalDateTime myStart = NOW.plusDays(3);

        GameEntity otherGame = saveGame("다른 사람 경기", otherCreator, otherStart);

        participate(otherGame, viewer, ACCEPT);

        GameEntity myGame = saveGame("내가 만든 경기", viewer, myStart);

        Long viewerId = viewer.getUserId();

        MyUpcomingGameResponse expectedOther =
                new MyUpcomingGameResponse(
                        otherGame.getGameId(),
                        "다른 사람 경기",
                        "장소-다른 사람 경기",
                        "서울특별시 송파구 테스트로 1",
                        SEOUL,
                        THREE_ON_THREE,
                        MIXED,
                        otherStart,
                        otherStart.plusHours(2),
                        6,
                        2,
                        RECRUITING,
                        false
                );

        MyUpcomingGameResponse expectedMyGame =
                new MyUpcomingGameResponse(
                        myGame.getGameId(),
                        "내가 만든 경기",
                        "장소-내가 만든 경기",
                        "서울특별시 송파구 테스트로 2",
                        SEOUL,
                        THREE_ON_THREE,
                        MIXED,
                        myStart,
                        myStart.plusHours(2),
                        6,
                        1,
                        RECRUITING,
                        true
                );

        flushAndClear();

        // when

        Page<MyUpcomingGameResponse> response = gameQueryRepository.findUpcomingGamesByUser(viewerId, PageRequest.of(0, 10), NOW);

        // then

        assertAll(
                () -> assertEquals(List.of(expectedOther, expectedMyGame), response.getContent()),
                () -> assertEquals(2L, response.getTotalElements())
        );

    }
    
    @Test
    @DisplayName("지난 경기의 전체 필드와 생성자 여부를 정확히 매핑")        
    void completed_mapsAllFieldsAndCreator() {
        // given
        LocalDateTime myStart = NOW.minusDays(1);
        LocalDateTime otherStart = NOW.minusDays(2);

        GameEntity myGame = saveGame(
                "내 지난 경기",
                viewer,
                myStart
        );

        GameEntity otherGame = saveGame(
                "다른 사람 지난 경기",
                otherCreator,
                otherStart
        );
        participate(otherGame, viewer, ACCEPT);

        Long viewerId = viewer.getUserId();

        MyCompletedGameResponse expectedOwn =
                new MyCompletedGameResponse(
                        myGame.getGameId(),
                        "내 지난 경기",
                        "장소-내 지난 경기",
                        "서울특별시 송파구 테스트로 1",
                        SEOUL,
                        THREE_ON_THREE,
                        MIXED,
                        myStart,
                        myStart.plusHours(2),
                        6,
                        1,
                        true
                );

        MyCompletedGameResponse expectedOther =
                new MyCompletedGameResponse(
                        otherGame.getGameId(),
                        "다른 사람 지난 경기",
                        "장소-다른 사람 지난 경기",
                        "서울특별시 송파구 테스트로 2",
                        SEOUL,
                        THREE_ON_THREE,
                        MIXED,
                        otherStart,
                        otherStart.plusHours(2),
                        6,
                        2,
                        false
                );

        flushAndClear();

        // when
        Page<MyCompletedGameResponse> result =
                gameQueryRepository.findCompletedGamesByUser(
                        viewerId,
                        PageRequest.of(0, 10),
                        NOW
                );

        // then
        assertAll(
                () -> assertEquals(
                        List.of(expectedOwn, expectedOther),
                        result.getContent()
                ),
                () -> assertEquals(2L, result.getTotalElements())
        );
    
    }

    @ParameterizedTest
    @ValueSource(ints = {1, 10, 20, 100})
    @DisplayName("페이지 크기와 관계없이 SELECT는 2회로 엔티티를 로딩하지 않는다.")
    void keepsQueryCountConstantWithoutLoadingEntities(int pageSize) {

        //given
        for (int index = 0; index < pageSize; index++) {
            saveGame(
                    "예정-" + index,
                    viewer,
                    NOW.plusDays(1).plusMinutes(index)
            );
            saveGame(
                    "지난-" + index,
                    viewer,
                    NOW.minusDays(1).minusMinutes(index)
            );
        }

        Long viewerId = viewer.getUserId();


        flushAndClear();

        // when & then

        assertProjectionQuery(pageSize, () -> gameQueryRepository.findUpcomingGamesByUser(
                viewerId, PageRequest.of(0, pageSize), NOW
        ));

        flushAndClear();

        assertProjectionQuery(pageSize, () -> gameQueryRepository.findCompletedGamesByUser(
                viewerId, PageRequest.of(0, pageSize), NOW
        ));


    }

    private void assertProjectionQuery(int expectedSize, Supplier<? extends Page<?>> query) {
        QueryRequestContext context =
                new QueryRequestContext("TEST", "my-game-projection");

        QueryRequestContextHolder.initialize(context);

        try {

            Page<?> result = query.get();

            int selectCount = context.getQueryTypeCountByType()
                    .getOrDefault(QueryType.SELECT, 0);

            int managedEntityCount = entityManager
                    .unwrap(Session.class)
                    .getStatistics()
                    .getEntityCount();

            assertAll(
                    () -> assertEquals(expectedSize, result.getNumberOfElements()),
                    () -> assertEquals((long) expectedSize, result.getTotalElements()),
                    () -> assertEquals(2, selectCount, "목록 SELECT 1회와 COUNT 1회"),
                    () -> assertEquals(0, managedEntityCount, "DTO 조회에서 엔티티 로딩을 하면 안된다.")
            );

        } finally {
            QueryRequestContextHolder.clear();
        }
    }

    private void participate(GameEntity game, UserEntity user, ParticipantGameStatus status) {

        LocalDateTime joinedAt = game.getStartDateTime().minusHours(3);

        ParticipantGameEntity participation = ParticipantGameEntity.createParticipation(game, user, joinedAt);

        switch (status) {
            case ACCEPT -> {
            }
            case CANCEL ->
                    participation.cancelParticipation(joinedAt.plusMinutes(1));
            case KICKOUT ->
                    participation.kickout(joinedAt.plusMinutes(1));
            case DELETE ->
                    participation.delete(joinedAt.plusMinutes(1));
        }

        participantGameRepository.save(participation);
    }

    private GameEntity saveGame(
            String title,
            UserEntity creator,
            LocalDateTime start
    ) {
        gameSequence++;

        LocalDateTime createdAt = start.minusDays(2);

        GameEntity game = gameRepository.save(
                GameEntity.create(
                        title,
                        "프로젝션 테스트 본문",
                        6,
                        INDOOR,
                        THREE_ON_THREE,
                        MIXED,
                        start,
                        start.plusHours(2),
                        "장소-" + title,
                        "서울특별시 송파구 테스트로 " + gameSequence,
                        SEOUL,
                        37.515,
                        127.073,
                        creator,
                        createdAt
                )
        );

        participantGameRepository.save(
                ParticipantGameEntity.createCreator(
                        game,
                        creator,
                        createdAt
                )
        );

        return game;
    }


    private UserEntity saveUser(String suffix) {
        return userRepository.save(
                UserEntity.create(
                    "test-" + suffix + "@test.com",
                        "encoded-password",
                        "test-" + suffix,
                        "testUser",
                        LocalDate.of(1997, 1, 1),
                        "010-1234-5678",
                        "서울특별시 송파구",
                        "101동 301호",
                        "21203",
                        Position.GUARD,
                        GenderType.MALE
                )
        );
    }

    private void flushAndClear() {
        entityManager.flush();
        entityManager.clear();
    }



}
