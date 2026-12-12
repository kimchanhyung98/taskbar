import CoreGraphics
import XCTest

extension WindowLiftAvoidanceTests {
    // MARK: - 창 위치 보정 세션의 상태 전환

    func testInitialDetectionWritesThenRecordsLift() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        var transition = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )

        XCTAssertEqual(
            transition.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 1, isRelift: false)
        )
        transition = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .writeFinished(generation: 1, at: 1000.6, actualFrame: target, reliftCount: 0)
        )

        guard case let .lifted(session) = transition.state else {
            return XCTFail("Expected lifted state")
        }
        XCTAssertEqual(session.reliftCount, 0)
        XCTAssertEqual(session.adjustedFrame, target)
        XCTAssertEqual(session.settledAt, 1000.6)
        XCTAssertEqual(session.standoffRounds, 0)
    }

    func testOneReliftIsAllowedThenThirdMaximizeDetectionAbandons() throws {
        // 각 최대화 재감지가 직전 쓰기 완료 후 1초 안에 들어와 앱의 재배치로 처리.
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        var transition = completedLift(generation: 1, target: target)

        transition = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .maximizedDetected(
                generation: 2,
                at: 1000.9,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(
            transition.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 2, isRelift: true)
        )
        transition = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .writeFinished(generation: 2, at: 1001.2, actualFrame: target, reliftCount: 1)
        )

        transition = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .maximizedDetected(
                generation: 3,
                at: 1001.6,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(transition.action, .abandon(.reliftLimitReached))
        guard case let .abandoned(session) = transition.state else {
            return XCTFail("Expected abandoned state")
        }
        XCTAssertEqual(session.reliftCount, 1)
        XCTAssertEqual(session.abandonedAt, 1001.6)

        let repeated = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .maximizedDetected(
                generation: 4,
                at: 1002.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(repeated.action, .none)
        guard case let .abandoned(repeatedSession) = repeated.state else {
            return XCTFail("Abandoned session must persist while the window remains maximized")
        }
        XCTAssertEqual(repeatedSession.abandonedAt, 1001.6, "이후 관찰에서는 abandonedAt을 유지해야 합니다.")
    }

    func testLeavingMaximizedClearsLiftedAndAbandonedSessions() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let manualFrame = CGRect(x: 180, y: 140, width: 1000, height: 700)
        let lifted = completedLift(generation: 1, target: target).state

        let clearedLifted = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .nonMaximizedObserved(generation: 2, at: 1000.8, frame: manualFrame)
        )
        XCTAssertEqual(clearedLifted, .init(state: .idle, action: .clear))

        let abandoned = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .maximizedDetected(
                generation: 2,
                at: 1000.9,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        let failed = WindowLiftAvoidance.reduce(
            state: abandoned.state,
            event: .writeFailed(generation: 2, at: 1001.0, reliftCount: 1)
        )
        guard case .abandoned = failed.state else { return XCTFail("Expected failed write to abandon") }

        let clearedAbandoned = WindowLiftAvoidance.reduce(
            state: failed.state,
            event: .nonMaximizedObserved(generation: 3, at: 1001.2, frame: manualFrame)
        )
        XCTAssertEqual(clearedAbandoned, .init(state: .idle, action: .clear))
    }

    func testObservingOurAdjustedFrameDoesNotClearSession() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let lifted = completedLift(generation: 1, target: target).state

        let transition = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .nonMaximizedObserved(
                generation: 2,
                at: 1000.8,
                frame: target.offsetBy(dx: 1, dy: -1)
            )
        )

        XCTAssertEqual(transition.action, .none)
        guard case let .lifted(session) = transition.state else {
            return XCTFail("Expected lifted session to remain active")
        }
        XCTAssertEqual(session.generation, 2)
        XCTAssertEqual(session.settledAt, 1000.6, "목표 프레임을 관찰하면 generation만 갱신하고 settledAt은 유지해야 합니다.")
    }

    func testStaleWriteCompletionAndObservationCannotChangeNewerSession() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 10,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state

        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: writing,
                event: .writeFinished(generation: 9, at: 1000.3, actualFrame: target, reliftCount: 0)
            ),
            .init(state: writing, action: .none)
        )

        let lifted = WindowLiftAvoidance.reduce(
            state: writing,
            event: .writeFinished(generation: 10, at: 1000.6, actualFrame: target, reliftCount: 0)
        ).state
        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: lifted,
                event: .nonMaximizedObserved(
                    generation: 9,
                    at: 1000.7,
                    frame: CGRect(x: 10, y: 10, width: 500, height: 500)
                )
            ),
            .init(state: lifted, action: .none)
        )
    }

    func testWritingManagedTrajectoryContinuesButExternalFrameClearsAndLateCompletionIsIgnored() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let midpoint = WindowLiftAvoidance.interpolatedFrame(
            from: visibleFrame,
            to: target,
            progress: 0.5
        )

        let managed = WindowLiftAvoidance.reduce(
            state: writing,
            event: .nonMaximizedObserved(generation: 2, at: 1000.2, frame: midpoint)
        )
        XCTAssertEqual(managed.action, .none)
        guard case let .writing(managedAttempt) = managed.state else {
            return XCTFail("Expected the managed trajectory to keep the write active")
        }
        XCTAssertEqual(managedAttempt.generation, 1)
        XCTAssertEqual(managedAttempt.latestObservationGeneration, 2)

        let manualFrame = CGRect(x: 140, y: 120, width: 900, height: 700)
        let cleared = WindowLiftAvoidance.reduce(
            state: managed.state,
            event: .nonMaximizedObserved(generation: 3, at: 1000.3, frame: manualFrame)
        )
        XCTAssertEqual(cleared, .init(state: .idle, action: .clear))

        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: cleared.state,
                event: .writeFinished(generation: 1, at: 1000.6, actualFrame: target, reliftCount: 0)
            ),
            .init(state: .idle, action: .none)
        )

        let restarted = WindowLiftAvoidance.reduce(
            state: cleared.state,
            event: .maximizedDetected(
                generation: 4,
                at: 1001.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(
            restarted.action,
            .write(
                targetFrame: target,
                rollbackFrame: visibleFrame,
                generation: 4,
                isRelift: false
            )
        )
        guard case let .writing(restartedAttempt) = restarted.state else {
            return XCTFail("Expected a fresh writing session")
        }
        XCTAssertEqual(restartedAttempt.reliftCount, 0)
    }

    func testWritingIgnoresOlderFrameFromTheOtherCGProbeCadence() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let midpoint = WindowLiftAvoidance.interpolatedFrame(
            from: visibleFrame,
            to: target,
            progress: 0.5
        )
        let manualFrame = CGRect(x: 140, y: 120, width: 900, height: 700)
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let newerManagedObservation = WindowLiftAvoidance.reduce(
            state: writing,
            event: .nonMaximizedObserved(generation: 3, at: 1000.2, frame: midpoint)
        )

        let lateExternalObservation = WindowLiftAvoidance.reduce(
            state: newerManagedObservation.state,
            event: .nonMaximizedObserved(generation: 2, at: 1000.25, frame: manualFrame)
        )
        XCTAssertEqual(
            lateExternalObservation,
            .init(
                state: newerManagedObservation.state,
                action: .none
            )
        )

        let completed = WindowLiftAvoidance.reduce(
            state: newerManagedObservation.state,
            event: .writeFinished(generation: 1, at: 1000.6, actualFrame: target, reliftCount: 0)
        )
        guard case let .lifted(session) = completed.state else {
            return XCTFail("Expected the original serial writer to complete")
        }
        XCTAssertEqual(session.generation, 3)
        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: completed.state,
                event: .nonMaximizedObserved(generation: 2, at: 1000.7, frame: manualFrame)
            ),
            .init(state: completed.state, action: .none)
        )

        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: completed.state,
                event: .nonMaximizedObserved(generation: 4, at: 1000.8, frame: manualFrame)
            ),
            .init(state: .idle, action: .clear)
        )
    }

    func testWriterCanReportOneInternalReliftAndSecondSnapSeparately() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 10,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state

        let completed = WindowLiftAvoidance.reduce(
            state: writing,
            event: .writeFinished(generation: 10, at: 1000.6, actualFrame: target, reliftCount: 1)
        )
        guard case let .lifted(lifted) = completed.state else {
            return XCTFail("Expected internally relifted write to complete")
        }
        XCTAssertEqual(lifted.reliftCount, 1)

        let secondWriting = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 20,
                at: 1002,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let abandoned = WindowLiftAvoidance.reduce(
            state: secondWriting,
            event: .reliftLimitReached(generation: 20, at: 1002.5, reliftCount: 1)
        )
        XCTAssertEqual(abandoned.action, .abandon(.reliftLimitReached))
        guard case let .abandoned(session) = abandoned.state else {
            return XCTFail("Expected second native snap to abandon")
        }
        XCTAssertEqual(session.reliftCount, 1)
        XCTAssertEqual(session.reason, .reliftLimitReached)
        XCTAssertEqual(session.abandonedAt, 1002.5)
    }

    func testTrueWriteFailureHasDedicatedEvent() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 4,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state

        let failed = WindowLiftAvoidance.reduce(
            state: writing,
            event: .writeFailed(generation: 4, at: 1000.4, reliftCount: 0)
        )
        XCTAssertEqual(failed.action, .abandon(.writeFailed))
        guard case let .abandoned(session) = failed.state else {
            return XCTFail("Expected true AX failure to abandon")
        }
        XCTAssertEqual(session.reason, .writeFailed)
        XCTAssertEqual(session.reliftCount, 0)
    }

    func testWriteFinishedEnforcesFinalTwoPointVerificationTolerance() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let withinTolerance = CGRect(
            x: target.minX,
            y: target.minY - 2,
            width: target.width,
            height: target.height + 2
        )
        let acceptedWriting = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let accepted = WindowLiftAvoidance.reduce(
            state: acceptedWriting,
            event: .writeFinished(generation: 1, at: 1000.6, actualFrame: withinTolerance, reliftCount: 0)
        )
        guard case .lifted = accepted.state else {
            return XCTFail("Expected a final frame at the 2pt boundary to be accepted")
        }

        let outsideTolerance = CGRect(
            x: target.minX,
            y: target.minY - 2.1,
            width: target.width,
            height: target.height + 2.1
        )
        let rejectedWriting = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 2,
                at: 1002,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let rejected = WindowLiftAvoidance.reduce(
            state: rejectedWriting,
            event: .writeFinished(generation: 2, at: 1002.6, actualFrame: outsideTolerance, reliftCount: 0)
        )
        XCTAssertEqual(rejected.action, .abandon(.writeFailed))
        guard case let .abandoned(session) = rejected.state else {
            return XCTFail("Expected a final frame outside 2pt to abandon")
        }
        XCTAssertEqual(session.reason, .writeFailed)
    }

    func testAnimationMismatchDecisionPreservesEveryRecoveryPath() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let midpoint = WindowLiftAvoidance.interpolatedFrame(
            from: visibleFrame,
            to: target,
            progress: 0.5
        )
        let manualFrame = CGRect(x: 140, y: 120, width: 900, height: 700)

        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: target),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .complete(actualFrame: target)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: midpoint),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .continueFromActual(actualFrame: midpoint)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: manualFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .clearSession(preservingFrame: manualFrame)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: visibleFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .restartFromNative(nativeFrame: visibleFrame, nextReliftCount: 1)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: visibleFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 1
            ),
            .reliftLimitReached(actualFrame: visibleFrame, reliftCount: 1)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .terminalWriteFailure,
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .abandonWriteFailed
        )
    }

    func testTwentyObservedRestoresEachStartANewNonReliftSession() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let manualFrame = CGRect(x: 160, y: 120, width: 920, height: 720)
        var state: WindowLiftAvoidance.SessionState = .idle
        var generation: UInt64 = 0
        var now: TimeInterval = 1000

        for _ in 0..<20 {
            generation += 1
            now += 0.2
            let writeGeneration = generation
            var transition = WindowLiftAvoidance.reduce(
                state: state,
                event: .maximizedDetected(
                    generation: writeGeneration,
                    at: now,
                    nativeFrame: visibleFrame,
                    targetFrame: target
                )
            )
            XCTAssertEqual(
                transition.action,
                .write(
                    targetFrame: target,
                    rollbackFrame: visibleFrame,
                    generation: writeGeneration,
                    isRelift: false
                )
            )
            now += 0.6
            transition = WindowLiftAvoidance.reduce(
                state: transition.state,
                event: .writeFinished(
                    generation: writeGeneration,
                    at: now,
                    actualFrame: target,
                    reliftCount: 0
                )
            )

            generation += 1
            now += 0.1
            transition = WindowLiftAvoidance.reduce(
                state: transition.state,
                event: .nonMaximizedObserved(generation: generation, at: now, frame: manualFrame)
            )
            XCTAssertEqual(transition, .init(state: .idle, action: .clear))
            state = transition.state
        }
    }

    // MARK: - 경과 시간으로 앱의 재최대화와 사용자 조작 구분

    func testMaximizeReappearingAfterReassertWindowStartsFreshSession() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let lifted = completedLift(generation: 1, target: target).state  // settledAt 1000.6

        // 쓰기 완료 후 1.6초가 지난 최대화 감지는 사용자 조작으로 보고 새 세션 시작.
        let viaDetection = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .maximizedDetected(
                generation: 2,
                at: 1002.2,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(
            viaDetection.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 2, isRelift: false)
        )
        guard case let .writing(freshAttempt) = viaDetection.state else {
            return XCTFail("Expected a fresh writing session")
        }
        XCTAssertEqual(freshAttempt.reliftCount, 0)
        XCTAssertEqual(freshAttempt.standoffRounds, 0)

        // 원래 프레임 관찰 경로도 올림·최대화 사이 반복만으로 새 세션 시작 가능.
        let viaObservation = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .nonMaximizedObserved(generation: 2, at: 1002.2, frame: visibleFrame)
        )
        XCTAssertEqual(
            viaObservation.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 2, isRelift: false)
        )
    }

    func testNativeSnapWithinWindowStillConsumesReliftBudget() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let lifted = completedLift(generation: 1, target: target).state  // settledAt 1000.6

        // 쓰기 완료 후 0.4초 안의 최대화 복귀는 앱의 재배치로 보고 재시도 횟수 사용.
        let transition = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .nonMaximizedObserved(generation: 2, at: 1001.0, frame: visibleFrame)
        )
        XCTAssertEqual(
            transition.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 2, isRelift: true)
        )
    }

    func testAbandonedExpiresAfterWindowAndCountsStandoffRound() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let abandoned = WindowLiftAvoidance.reduce(
            state: writing,
            event: .writeFailed(generation: 1, at: 1000.5, reliftCount: 0)
        ).state  // abandonedAt 1000.5

        // 재배치 판정 구간 안에서는 포기 상태와 최초 abandonedAt 유지.
        let held = WindowLiftAvoidance.reduce(
            state: abandoned,
            event: .maximizedDetected(
                generation: 2,
                at: 1001.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(held.action, .none)
        guard case let .abandoned(heldSession) = held.state else {
            return XCTFail("Expected abandoned to hold within the reassert window")
        }
        XCTAssertEqual(heldSession.abandonedAt, 1000.5)

        // 1001.6은 마지막 관찰에서 0.6초, 최초 abandonedAt에서 1.1초 경과.
        // 최초 포기 시각을 기준으로 재개하고 대치 횟수 증가.
        let reopened = WindowLiftAvoidance.reduce(
            state: held.state,
            event: .maximizedDetected(
                generation: 3,
                at: 1001.6,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(
            reopened.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 3, isRelift: false)
        )
        guard case let .writing(reopenedAttempt) = reopened.state else {
            return XCTFail("Expected an expired abandoned session to reopen")
        }
        XCTAssertEqual(reopenedAttempt.reliftCount, 0)
        XCTAssertEqual(reopenedAttempt.standoffRounds, 1)

        // 원래 프레임 관찰 경로에서도 포기 상태 만료 후 재개.
        let reopenedViaObservation = WindowLiftAvoidance.reduce(
            state: held.state,
            event: .nonMaximizedObserved(generation: 3, at: 1001.6, frame: visibleFrame)
        )
        guard case let .writing(observedAttempt) = reopenedViaObservation.state else {
            return XCTFail("Expected native observation to reopen an expired abandoned session")
        }
        XCTAssertEqual(observedAttempt.standoffRounds, 1)
    }

    func testStandoffRoundsCapLocksUntilExternalFrameResets() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let manualFrame = CGRect(x: 160, y: 120, width: 920, height: 720)

        func abandonedState(
            from state: WindowLiftAvoidance.SessionState,
            generation: UInt64,
            detectedAt: TimeInterval,
            failedAt: TimeInterval,
            expectedRounds: Int
        ) -> WindowLiftAvoidance.SessionState {
            let writing = WindowLiftAvoidance.reduce(
                state: state,
                event: .maximizedDetected(
                    generation: generation,
                    at: detectedAt,
                    nativeFrame: visibleFrame,
                    targetFrame: target
                )
            )
            guard case let .writing(attempt) = writing.state else {
                XCTFail("precondition failed: expected writing state")
                return writing.state
            }
            XCTAssertEqual(attempt.standoffRounds, expectedRounds)
            return WindowLiftAvoidance.reduce(
                state: writing.state,
                event: .writeFailed(generation: generation, at: failedAt, reliftCount: 0)
            ).state
        }

        // 최초 포기 뒤 두 번 재개하여 대치 횟수 2에 도달하면 세 번째 재개 차단.
        var state = abandonedState(
            from: .idle,
            generation: 1,
            detectedAt: 1000,
            failedAt: 1000.5,
            expectedRounds: 0
        )
        state = abandonedState(
            from: state,
            generation: 2,
            detectedAt: 1002.5,
            failedAt: 1003.0,
            expectedRounds: 1
        )
        state = abandonedState(
            from: state,
            generation: 3,
            detectedAt: 1005.0,
            failedAt: 1005.5,
            expectedRounds: 2
        )

        let locked = WindowLiftAvoidance.reduce(
            state: state,
            event: .maximizedDetected(
                generation: 4,
                at: 1008.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(locked.action, .none)
        guard case let .abandoned(lockedSession) = locked.state else {
            return XCTFail("Expected the standoff cap to lock the session")
        }
        XCTAssertEqual(lockedSession.standoffRounds, 2)

        // 외부 프레임 관찰로 세션을 지우면 다음 최대화부터 횟수 초기화.
        let cleared = WindowLiftAvoidance.reduce(
            state: locked.state,
            event: .nonMaximizedObserved(generation: 5, at: 1008.5, frame: manualFrame)
        )
        XCTAssertEqual(cleared, .init(state: .idle, action: .clear))
        let fresh = WindowLiftAvoidance.reduce(
            state: cleared.state,
            event: .maximizedDetected(
                generation: 6,
                at: 1009.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        guard case let .writing(freshAttempt) = fresh.state else {
            return XCTFail("Expected a fresh session after external reset")
        }
        XCTAssertEqual(freshAttempt.standoffRounds, 0)
        XCTAssertEqual(freshAttempt.reliftCount, 0)
    }

    func testAnimationStallIsContinueNotRestart() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let midpoint = WindowLiftAvoidance.interpolatedFrame(
            from: visibleFrame,
            to: target,
            progress: 0.5
        )

        // 최초 프레임의 늦은 반영은 마지막 확인 위치와 같으므로 횟수 소모 없이 계속.
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: visibleFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0,
                lastAcknowledgedFrame: visibleFrame
            ),
            .continueFromActual(actualFrame: visibleFrame)
        )
        // 애니메이션 중 확인 위치에서 원래 프레임으로 되돌아오면 앱 재배치로 보고 재시도.
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: visibleFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0,
                lastAcknowledgedFrame: midpoint
            ),
            .restartFromNative(nativeFrame: visibleFrame, nextReliftCount: 1)
        )
        // 중간 프레임이 마지막 확인 위치와 같으면 그대로 계속.
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: midpoint),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0,
                lastAcknowledgedFrame: midpoint
            ),
            .continueFromActual(actualFrame: midpoint)
        )
        // 마지막 확인 위치와 같더라도 목표에 도착했으면 완료 우선.
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: target),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0,
                lastAcknowledgedFrame: target
            ),
            .complete(actualFrame: target)
        )
    }

    func testDetourReturnCountsAStandoffRoundAndStopsAtTheCap() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))

        let first = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .detourReturnObserved(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target,
                standoffRounds: 0
            )
        )
        guard case let .writing(attempt) = first.state else {
            return XCTFail("Expected a lift that carries the standoff round")
        }
        XCTAssertEqual(attempt.standoffRounds, 1)
        XCTAssertEqual(attempt.reliftCount, 0)
        XCTAssertEqual(
            first.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 1, isRelift: false)
        )

        let capped = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .detourReturnObserved(
                generation: 2,
                at: 1002,
                nativeFrame: visibleFrame,
                targetFrame: target,
                standoffRounds: WindowLiftAvoidance.maximumStandoffRounds - 1
            )
        )
        XCTAssertEqual(capped.action, .abandon(.reliftLimitReached))
        guard case let .abandoned(session) = capped.state else {
            return XCTFail("Expected the cap to park the window without a write")
        }
        XCTAssertEqual(session.standoffRounds, WindowLiftAvoidance.maximumStandoffRounds)

        // 대치 횟수 상한에 도달하면 최대화가 오래 유지되어도 재개하지 않음.
        let later = WindowLiftAvoidance.reduce(
            state: capped.state,
            event: .maximizedDetected(generation: 3, at: 1030, nativeFrame: visibleFrame, targetFrame: target)
        )
        XCTAssertEqual(later.action, .none)
        // 외부 프레임 관찰로 현재 대치 종료.
        let cleared = WindowLiftAvoidance.reduce(
            state: later.state,
            event: .nonMaximizedObserved(
                generation: 4,
                at: 1031,
                frame: CGRect(x: 160, y: 120, width: 920, height: 720)
            )
        )
        XCTAssertEqual(cleared, .init(state: .idle, action: .clear))
    }

    func testDetourReturnIsIgnoredOutsideIdleAndOnlyCountsWithinTheReassertWindow() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let lifted = WindowLiftAvoidance.SessionState.lifted(
            WindowLiftAvoidance.LiftedSession(
                generation: 1,
                nativeFrame: visibleFrame,
                adjustedFrame: target,
                reliftCount: 0,
                settledAt: 100,
                standoffRounds: 0
            )
        )
        let ignored = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .detourReturnObserved(
                generation: 2,
                at: 100.5,
                nativeFrame: visibleFrame,
                targetFrame: target,
                standoffRounds: 0
            )
        )
        XCTAssertEqual(ignored, .init(state: lifted, action: .none))

        XCTAssertTrue(WindowLiftAvoidance.isDetourReturn(clearedAt: 100, at: 100.3))
        XCTAssertTrue(
            WindowLiftAvoidance.isDetourReturn(
                clearedAt: 100,
                at: 100 + WindowLiftAvoidance.appReassertWindow
            )
        )
        XCTAssertFalse(
            WindowLiftAvoidance.isDetourReturn(
                clearedAt: 100,
                at: 100 + WindowLiftAvoidance.appReassertWindow + 0.01
            )
        )
    }

    func testLockedStandoffStopsRetryingAndResetsOnlyOnExternalFrame() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let manualFrame = CGRect(x: 160, y: 120, width: 920, height: 720)

        func failedSession(
            from state: WindowLiftAvoidance.SessionState,
            generation: UInt64,
            detectedAt: TimeInterval,
            failedAt: TimeInterval
        ) -> WindowLiftAvoidance.SessionState {
            let writing = WindowLiftAvoidance.reduce(
                state: state,
                event: .maximizedDetected(
                    generation: generation,
                    at: detectedAt,
                    nativeFrame: visibleFrame,
                    targetFrame: target
                )
            ).state
            return WindowLiftAvoidance.reduce(
                state: writing,
                event: .writeFailed(generation: generation, at: failedAt, reliftCount: 0)
            ).state
        }

        var state = failedSession(from: .idle, generation: 1, detectedAt: 1000, failedAt: 1000.5)
        state = failedSession(from: state, generation: 2, detectedAt: 1002.5, failedAt: 1003.0)
        state = failedSession(from: state, generation: 3, detectedAt: 1005.0, failedAt: 1005.5)
        // 대치 횟수는 상한에 도달하고 abandonedAt은 1005.5.

        // 상한 도달 후 14.5초가 지나도 포기 상태를 유지하고 쓰기 없음.
        // 주기적 재시도로 타일 창의 아래 변이 반복해서 움직이는 회귀 방지.
        let stillLocked = WindowLiftAvoidance.reduce(
            state: state,
            event: .maximizedDetected(
                generation: 4,
                at: 1020.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(stillLocked.action, .none)
        guard case let .abandoned(lockedSession) = stillLocked.state else {
            return XCTFail("Expected the standoff cap to keep the session locked, no slow retry")
        }
        XCTAssertEqual(lockedSession.standoffRounds, WindowLiftAvoidance.maximumStandoffRounds)

        // 최대화가 아닌 외부 프레임을 관찰해야 세션을 지우고 다음 횟수를 초기화.
        let cleared = WindowLiftAvoidance.reduce(
            state: stillLocked.state,
            event: .nonMaximizedObserved(generation: 5, at: 1021.0, frame: manualFrame)
        )
        XCTAssertEqual(cleared, .init(state: .idle, action: .clear))
        let fresh = WindowLiftAvoidance.reduce(
            state: cleared.state,
            event: .maximizedDetected(
                generation: 6,
                at: 1022.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        guard case let .writing(freshAttempt) = fresh.state else {
            return XCTFail("Expected a fresh session after the external reset")
        }
        XCTAssertEqual(freshAttempt.standoffRounds, 0)
        XCTAssertEqual(freshAttempt.reliftCount, 0)
    }

    func testUserPacedZoomToggleBetweenLiftedAndMaximizedAlwaysRelifts() throws {
        // 외부 프레임 없이 올림·최대화만 반복해도 사용자 간격이 1초를 넘으면 새 세션 시작.
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        var state = completedLift(generation: 1, target: target).state
        var generation: UInt64 = 1
        var settledAt: TimeInterval = 1000.6

        for round in 0..<5 {
            // 사용자가 올린 위치를 보는 동안 목표 프레임 관찰.
            generation += 1
            var transition = WindowLiftAvoidance.reduce(
                state: state,
                event: .nonMaximizedObserved(generation: generation, at: settledAt + 1.0, frame: target)
            )
            XCTAssertEqual(transition.action, .none, "반복 \(round)에서 목표 프레임을 관찰하면 현재 세션을 유지해야 합니다.")

            // 쓰기 완료 후 재배치 판정 구간을 넘겨 원래 최대화 프레임으로 전환.
            generation += 1
            let reMaximizedAt = settledAt + 2.0
            transition = WindowLiftAvoidance.reduce(
                state: transition.state,
                event: .nonMaximizedObserved(generation: generation, at: reMaximizedAt, frame: visibleFrame)
            )
            XCTAssertEqual(
                transition.action,
                .write(
                    targetFrame: target,
                    rollbackFrame: visibleFrame,
                    generation: generation,
                    isRelift: false
                ),
                "반복 \(round)에서 사용자가 다시 최대화하면 새 세션을 시작해야 합니다."
            )

            // 쓰기 완료로 올림 상태에 들어간 뒤 다음 사용자 조작 반복.
            settledAt = reMaximizedAt + 0.6
            transition = WindowLiftAvoidance.reduce(
                state: transition.state,
                event: .writeFinished(
                    generation: generation,
                    at: settledAt,
                    actualFrame: target,
                    reliftCount: 0
                )
            )
            guard case let .lifted(session) = transition.state else {
                return XCTFail("round \(round): expected lifted state")
            }
            XCTAssertEqual(session.reliftCount, 0)
            XCTAssertEqual(session.standoffRounds, 0)
            state = transition.state
        }
    }

    /// 기본 시각은 감지 1000초·쓰기 완료 1000.6초. 앱 재배치 판정은 완료 시각 기준.
    private func completedLift(
        generation: UInt64,
        target: CGRect,
        detectedAt: TimeInterval = 1000,
        settledAt: TimeInterval = 1000.6
    ) -> WindowLiftAvoidance.Transition {
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: generation,
                at: detectedAt,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        return WindowLiftAvoidance.reduce(
            state: writing.state,
            event: .writeFinished(
                generation: generation,
                at: settledAt,
                actualFrame: target,
                reliftCount: 0
            )
        )
    }
}
