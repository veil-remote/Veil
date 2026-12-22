---- MODULE SessionNetworkReconnect ----
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
  FixEnabled,            \* BOOLEAN: TRUE = hardened client, FALSE = pre-fix client
  MaxEpoch,              \* Positive integer bound on monotonic connection epochs (e.g., 4)
  MaxWatchdog,           \* Positive integer bound on post-reconnect first-frame watchdog steps (e.g., 2)
  MaxReconnectAttempts,  \* Positive integer bound on consecutive auto-reconnect attempts before failure (e.g., 2)
  Mutation               \* "none" for normal checks; isolated named mutation IDs for witness checks

Paths == {"wifi", "cell", "tailscale", "offline"}
OnlinePaths == {"wifi", "cell", "tailscale"}
ClientStates == {"connecting", "streaming", "reconnecting", "failed"}
TransportEventKinds == {"onError", "detach"}
CardShells == {
  "none",
  "unified_connecting",
  "unified_reconnecting",
  "unified_failed",
  "legacy_custom_banner",
  "missing"
}
AllowedMutations == {
  "none",
  "mut_typeok",
  "mut_unified_card",
  "mut_no_stale_epoch",
  "mut_no_black_screen",
  "mut_failed_hides_live",
  "mut_no_stale_transport"
}

ASSUME FixEnabled \in BOOLEAN
ASSUME MaxEpoch \in Nat /\ MaxEpoch >= 3
ASSUME MaxWatchdog \in Nat /\ MaxWatchdog >= 2
ASSUME MaxReconnectAttempts \in Nat /\ MaxReconnectAttempts >= 1
ASSUME Mutation \in AllowedMutations

VARIABLES
  netPath,                \* OS network path: "wifi", "cell", "tailscale", "offline"
  boundPath,              \* Online path on which current/last transport was established
  clientState,            \* "connecting", "streaming", "reconnecting", "failed"
  wasAdmitted,            \* BOOLEAN: whether initial session ever reached streaming
  clientEpoch,            \* 1..MaxEpoch: monotonic connection epoch (never resets on retry)
  reconnectAttempts,      \* 0..MaxReconnectAttempts: auto-reconnect attempts since last manual retry/init
  transportAlive,         \* BOOLEAN: active transport is usable on current netPath
  senderAttached,         \* BOOLEAN: OrderedFrameSender is attached to an active transport
  senderEpoch,            \* 0..MaxEpoch: epoch bound to OrderedFrameSender (0 when detached)
  inFlightPkts,           \* set of [epoch: 1..MaxEpoch, isIDR: BOOLEAN]
  inFlightTransportEvents,\* set of [epoch: 1..MaxEpoch, kind: {"onError", "detach"}]
  decoderEpoch,           \* 1..MaxEpoch: epoch last prepared in decoder
  waitingForIDR,          \* BOOLEAN: decoder requires IDR before revealing live layer
  firstFrameRendered,     \* BOOLEAN: at least one frame rendered in current connection
  hasBridgeSnapshot,      \* BOOLEAN: frozen last-frame bridge snapshot held during reconnect
  liveLayerRevealed,      \* BOOLEAN: live video surface exposed instead of bridge/black
  watchdogStep,           \* 0..MaxWatchdog: post-reconnect first-frame watchdog progress
  cardShell,              \* current connection UI card shell
  lastTeardownEventEpoch, \* 0..MaxEpoch: epoch carried by event/action that triggered last teardown
  lastTeardownTargetEpoch \* 0..MaxEpoch: active clientEpoch that was torn down

vars == <<
  netPath, boundPath, clientState, wasAdmitted, clientEpoch,
  reconnectAttempts, transportAlive, senderAttached, senderEpoch,
  inFlightPkts, inFlightTransportEvents, decoderEpoch, waitingForIDR,
  firstFrameRendered, hasBridgeSnapshot, liveLayerRevealed,
  watchdogStep, cardShell, lastTeardownEventEpoch, lastTeardownTargetEpoch
>>

ExpectedUnifiedCard(state) ==
  CASE state = "connecting"   -> "unified_connecting"
    [] state = "reconnecting" -> "unified_reconnecting"
    [] state = "failed"       -> "unified_failed"
    [] OTHER                  -> "none"

TypeOK ==
  /\ netPath \in Paths
  /\ boundPath \in OnlinePaths
  /\ clientState \in ClientStates
  /\ wasAdmitted \in BOOLEAN
  /\ clientEpoch \in 1..MaxEpoch
  /\ reconnectAttempts \in 0..MaxReconnectAttempts
  /\ transportAlive \in BOOLEAN
  /\ senderAttached \in BOOLEAN
  /\ senderEpoch \in 0..MaxEpoch
  /\ inFlightPkts \subseteq [epoch: 1..MaxEpoch, isIDR: BOOLEAN]
  /\ inFlightTransportEvents \subseteq [epoch: 1..MaxEpoch, kind: TransportEventKinds]
  /\ decoderEpoch \in 1..MaxEpoch
  /\ waitingForIDR \in BOOLEAN
  /\ firstFrameRendered \in BOOLEAN
  /\ hasBridgeSnapshot \in BOOLEAN
  /\ liveLayerRevealed \in BOOLEAN
  /\ watchdogStep \in 0..MaxWatchdog
  /\ cardShell \in CardShells
  /\ lastTeardownEventEpoch \in 0..MaxEpoch
  /\ lastTeardownTargetEpoch \in 0..MaxEpoch

Init ==
  /\ netPath = "wifi"
  /\ boundPath = "wifi"
  /\ clientState = "connecting"
  /\ wasAdmitted = FALSE
  /\ clientEpoch = 1
  /\ reconnectAttempts = 0
  /\ transportAlive = TRUE
  /\ senderAttached = TRUE
  /\ senderEpoch = 1
  /\ inFlightPkts = {}
  /\ inFlightTransportEvents = {}
  /\ decoderEpoch = 1
  /\ waitingForIDR = TRUE
  /\ firstFrameRendered = FALSE
  /\ hasBridgeSnapshot = FALSE
  /\ liveLayerRevealed = FALSE
  /\ watchdogStep = 0
  /\ cardShell = "unified_connecting"
  /\ lastTeardownEventEpoch = 0
  /\ lastTeardownTargetEpoch = 0

\* Initial handshake completes and Host sends IDR for epoch 1
InitialSessionReady ==
  /\ clientState = "connecting"
  /\ transportAlive
  /\ netPath \in OnlinePaths
  /\ clientState' = "streaming"
  /\ wasAdmitted' = TRUE
  /\ boundPath' = netPath
  /\ inFlightPkts' = inFlightPkts \cup {[epoch |-> clientEpoch, isIDR |-> TRUE]}
  /\ cardShell' = "none"
  /\ UNCHANGED <<netPath, clientEpoch, reconnectAttempts, transportAlive,
               senderAttached, senderEpoch, inFlightTransportEvents,
               decoderEpoch, waitingForIDR, firstFrameRendered,
               hasBridgeSnapshot, liveLayerRevealed, watchdogStep,
               lastTeardownEventEpoch, lastTeardownTargetEpoch>>

\* Host emits normal P-frames while streaming on current epoch
HostEmitPFrame ==
  /\ clientState = "streaming"
  /\ transportAlive
  /\ inFlightPkts' = inFlightPkts \cup {[epoch |-> clientEpoch, isIDR |-> FALSE]}
  /\ UNCHANGED <<netPath, boundPath, clientState, wasAdmitted, clientEpoch,
               reconnectAttempts, transportAlive, senderAttached, senderEpoch,
               inFlightTransportEvents, decoderEpoch, waitingForIDR,
               firstFrameRendered, hasBridgeSnapshot, liveLayerRevealed,
               watchdogStep, cardShell, lastTeardownEventEpoch,
               lastTeardownTargetEpoch>>

\* Host emits IDR when requested (either new session or keyframe request)
HostEmitIDR ==
  /\ clientState \in {"streaming", "reconnecting"}
  /\ transportAlive
  /\ inFlightPkts' = inFlightPkts \cup {[epoch |-> clientEpoch, isIDR |-> TRUE]}
  /\ UNCHANGED <<netPath, boundPath, clientState, wasAdmitted, clientEpoch,
               reconnectAttempts, transportAlive, senderAttached, senderEpoch,
               inFlightTransportEvents, decoderEpoch, waitingForIDR,
               firstFrameRendered, hasBridgeSnapshot, liveLayerRevealed,
               watchdogStep, cardShell, lastTeardownEventEpoch,
               lastTeardownTargetEpoch>>

\* Client decoder receives a video packet from the socket/buffer
ReceiveVideoPacket ==
  \E pkt \in inFlightPkts :
    /\ inFlightPkts' = inFlightPkts \ {pkt}
    /\ IF FixEnabled
       THEN
         IF clientState = "failed"
         THEN
           \* Fixed: failed session must never accept or reveal decoded video frames
           UNCHANGED <<decoderEpoch, waitingForIDR, firstFrameRendered,
                        liveLayerRevealed, watchdogStep>>
         ELSE IF Mutation /= "mut_no_stale_epoch" /\ pkt.epoch /= clientEpoch
         THEN
           \* Fixed: drop stale-epoch packets completely
           UNCHANGED <<decoderEpoch, waitingForIDR, firstFrameRendered,
                        liveLayerRevealed, watchdogStep>>
         ELSE IF waitingForIDR /\ ~pkt.isIDR
              THEN
                \* Fixed: gate P-frames while waiting for post-reconnect IDR
                UNCHANGED <<decoderEpoch, waitingForIDR, firstFrameRendered,
                             liveLayerRevealed, watchdogStep>>
              ELSE
                /\ decoderEpoch' = pkt.epoch
                /\ waitingForIDR' = FALSE
                /\ firstFrameRendered' = TRUE
                /\ liveLayerRevealed' = TRUE
                /\ watchdogStep' = 0
       ELSE
         \* Buggy: no epoch gate; stale P-frame or stale IDR poisons decoder state
         /\ decoderEpoch' = pkt.epoch
         /\ IF pkt.isIDR
            THEN
              /\ waitingForIDR' = FALSE
              /\ firstFrameRendered' = TRUE
              /\ liveLayerRevealed' = TRUE
            ELSE IF ~waitingForIDR
              THEN
                /\ firstFrameRendered' = TRUE
                /\ liveLayerRevealed' = TRUE
                /\ UNCHANGED waitingForIDR
              ELSE
                /\ UNCHANGED <<waitingForIDR, firstFrameRendered, liveLayerRevealed>>
         /\ UNCHANGED watchdogStep
    /\ UNCHANGED <<netPath, boundPath, clientState, wasAdmitted, clientEpoch,
                 reconnectAttempts, transportAlive, senderAttached, senderEpoch,
                 inFlightTransportEvents, hasBridgeSnapshot, cardShell,
                 lastTeardownEventEpoch, lastTeardownTargetEpoch>>

\* OS network path changes (Wi-Fi <-> Cellular <-> Tailscale <-> Offline)
NetPathSwitch(newPath) ==
  /\ newPath \in Paths
  /\ newPath /= netPath
  /\ netPath' = newPath
  /\ IF clientState = "streaming"
     THEN
       /\ inFlightTransportEvents' =
            inFlightTransportEvents \cup {
              [epoch |-> clientEpoch, kind |-> "onError"],
              [epoch |-> clientEpoch, kind |-> "detach"]
            }
       /\ transportAlive' = FALSE
       /\ IF FixEnabled
          THEN
            IF Mutation = "mut_no_black_screen"
            THEN
              \* Mutant: misses OS path monitor on active stream, leaving dead transport in streaming
              UNCHANGED <<boundPath, clientState, wasAdmitted, clientEpoch,
                           reconnectAttempts, senderAttached, senderEpoch,
                           inFlightPkts, decoderEpoch, waitingForIDR,
                           firstFrameRendered, hasBridgeSnapshot,
                           liveLayerRevealed, watchdogStep, cardShell,
                           lastTeardownEventEpoch, lastTeardownTargetEpoch>>
            ELSE IF clientEpoch < MaxEpoch /\ reconnectAttempts < MaxReconnectAttempts
            THEN
              \* Fixed: OS path monitor fires, captures bridge, resets decoder & enters reconnecting
              /\ clientState' = "reconnecting"
              /\ reconnectAttempts' = reconnectAttempts + 1
              /\ senderAttached' = FALSE
              /\ senderEpoch' = 0
              /\ lastTeardownEventEpoch' = clientEpoch
              /\ lastTeardownTargetEpoch' = clientEpoch
              /\ hasBridgeSnapshot' = (hasBridgeSnapshot \/ firstFrameRendered)
              /\ liveLayerRevealed' = FALSE
              /\ firstFrameRendered' = FALSE
              /\ waitingForIDR' = TRUE
              /\ decoderEpoch' = clientEpoch + 1
              /\ clientEpoch' = clientEpoch + 1
              /\ watchdogStep' = 0
              /\ cardShell' =
                   IF Mutation = "mut_unified_card"
                   THEN "legacy_custom_banner"
                   ELSE "unified_reconnecting"
              /\ UNCHANGED <<boundPath, wasAdmitted, inFlightPkts>>
            ELSE
              \* Reconnect budget or monotonic epoch horizon reached: enter failed cleanly
              /\ clientState' = "failed"
              /\ senderAttached' = FALSE
              /\ senderEpoch' = 0
              /\ lastTeardownEventEpoch' = clientEpoch
              /\ lastTeardownTargetEpoch' = clientEpoch
              /\ hasBridgeSnapshot' = (hasBridgeSnapshot \/ firstFrameRendered)
              /\ liveLayerRevealed' = FALSE
              /\ firstFrameRendered' = FALSE
              /\ waitingForIDR' = TRUE
              /\ cardShell' = "unified_failed"
              /\ UNCHANGED <<boundPath, wasAdmitted, clientEpoch, reconnectAttempts,
                           inFlightPkts, decoderEpoch, watchdogStep>>
          ELSE
            \* Buggy: no OS path monitor on active stream; transport dies silently
            /\ senderAttached' = FALSE
            /\ senderEpoch' = 0
            /\ lastTeardownEventEpoch' = clientEpoch
            /\ lastTeardownTargetEpoch' = clientEpoch
            /\ UNCHANGED <<boundPath, clientState, wasAdmitted, clientEpoch,
                         reconnectAttempts, inFlightPkts, decoderEpoch,
                         waitingForIDR, firstFrameRendered, hasBridgeSnapshot,
                         liveLayerRevealed, watchdogStep, cardShell>>
     ELSE IF clientState = "connecting"
     THEN
       /\ inFlightTransportEvents' =
            inFlightTransportEvents \cup {
              [epoch |-> clientEpoch, kind |-> "onError"],
              [epoch |-> clientEpoch, kind |-> "detach"]
            }
       /\ IF FixEnabled
          THEN
            IF clientEpoch < MaxEpoch /\ reconnectAttempts < MaxReconnectAttempts
            THEN
              /\ clientEpoch' = clientEpoch + 1
              /\ decoderEpoch' = clientEpoch + 1
              /\ reconnectAttempts' = reconnectAttempts + 1
              /\ waitingForIDR' = TRUE
              /\ firstFrameRendered' = FALSE
              /\ liveLayerRevealed' = FALSE
              /\ lastTeardownEventEpoch' = clientEpoch
              /\ lastTeardownTargetEpoch' = clientEpoch
              /\ IF newPath \in OnlinePaths
                 THEN
                   /\ transportAlive' = TRUE
                   /\ senderAttached' = TRUE
                   /\ senderEpoch' = clientEpoch + 1
                   /\ boundPath' = newPath
                 ELSE
                   /\ transportAlive' = FALSE
                   /\ senderAttached' = FALSE
                   /\ senderEpoch' = 0
                   /\ UNCHANGED boundPath
              /\ UNCHANGED <<clientState, wasAdmitted, inFlightPkts,
                           hasBridgeSnapshot, watchdogStep, cardShell>>
            ELSE
              /\ clientState' = "failed"
              /\ transportAlive' = FALSE
              /\ senderAttached' = FALSE
              /\ senderEpoch' = 0
              /\ lastTeardownEventEpoch' = clientEpoch
              /\ lastTeardownTargetEpoch' = clientEpoch
              /\ liveLayerRevealed' = FALSE
              /\ firstFrameRendered' = FALSE
              /\ waitingForIDR' = TRUE
              /\ cardShell' = "unified_failed"
              /\ UNCHANGED <<boundPath, wasAdmitted, clientEpoch, reconnectAttempts,
                           inFlightPkts, decoderEpoch, hasBridgeSnapshot, watchdogStep>>
          ELSE
            /\ transportAlive' = FALSE
            /\ senderAttached' = FALSE
            /\ senderEpoch' = 0
            /\ lastTeardownEventEpoch' = clientEpoch
            /\ lastTeardownTargetEpoch' = clientEpoch
            /\ UNCHANGED <<boundPath, clientState, wasAdmitted, clientEpoch,
                         reconnectAttempts, inFlightPkts, decoderEpoch,
                         waitingForIDR, firstFrameRendered, hasBridgeSnapshot,
                         liveLayerRevealed, watchdogStep, cardShell>>
     ELSE
       UNCHANGED <<boundPath, clientState, wasAdmitted, clientEpoch,
                    reconnectAttempts, transportAlive, senderAttached, senderEpoch,
                    inFlightPkts, inFlightTransportEvents, decoderEpoch,
                    waitingForIDR, firstFrameRendered, hasBridgeSnapshot,
                    liveLayerRevealed, watchdogStep, cardShell,
                    lastTeardownEventEpoch, lastTeardownTargetEpoch>>

\* Silent transport timeout/error without an OS netPath change (keepalive / QUIC idle timeout)
TransportSocketTimeout ==
  /\ clientState = "streaming"
  /\ transportAlive
  /\ inFlightTransportEvents' =
       inFlightTransportEvents \cup {
         [epoch |-> clientEpoch, kind |-> "onError"],
         [epoch |-> clientEpoch, kind |-> "detach"]
       }
  /\ transportAlive' = FALSE
  /\ senderAttached' = FALSE
  /\ senderEpoch' = 0
  /\ lastTeardownEventEpoch' = clientEpoch
  /\ lastTeardownTargetEpoch' = clientEpoch
  /\ IF FixEnabled
     THEN
       IF clientEpoch < MaxEpoch /\ reconnectAttempts < MaxReconnectAttempts
       THEN
         /\ clientState' = "reconnecting"
         /\ reconnectAttempts' = reconnectAttempts + 1
         /\ hasBridgeSnapshot' = (hasBridgeSnapshot \/ firstFrameRendered)
         /\ liveLayerRevealed' = FALSE
         /\ firstFrameRendered' = FALSE
         /\ waitingForIDR' = TRUE
         /\ decoderEpoch' = clientEpoch + 1
         /\ clientEpoch' = clientEpoch + 1
         /\ watchdogStep' = 0
         /\ cardShell' = "unified_reconnecting"
       ELSE
         /\ clientState' = "failed"
         /\ hasBridgeSnapshot' = (hasBridgeSnapshot \/ firstFrameRendered)
         /\ liveLayerRevealed' = FALSE
         /\ firstFrameRendered' = FALSE
         /\ waitingForIDR' = TRUE
         /\ cardShell' = "unified_failed"
         /\ UNCHANGED <<clientEpoch, reconnectAttempts, decoderEpoch, watchdogStep>>
     ELSE
       \* Buggy: transport dies silently while UI remains in streaming until delayed detection
       UNCHANGED <<clientState, clientEpoch, reconnectAttempts, decoderEpoch,
                    waitingForIDR, firstFrameRendered, hasBridgeSnapshot,
                    liveLayerRevealed, watchdogStep, cardShell>>
  /\ UNCHANGED <<netPath, boundPath, wasAdmitted, inFlightPkts>>

\* Legacy delayed drop detection (reachable only on pre-fix client where streaming can have ~transportAlive)
TransportDropDetected ==
  /\ ~FixEnabled
  /\ ~transportAlive
  /\ clientState = "streaming"
  /\ clientEpoch < MaxEpoch
  /\ clientState' = "reconnecting"
  /\ clientEpoch' = clientEpoch + 1
  /\ hasBridgeSnapshot' = FALSE
  /\ cardShell' = "legacy_custom_banner"
  /\ UNCHANGED <<netPath, boundPath, wasAdmitted, reconnectAttempts,
               transportAlive, senderAttached, senderEpoch, inFlightPkts,
               inFlightTransportEvents, decoderEpoch, waitingForIDR,
               firstFrameRendered, liveLayerRevealed, watchdogStep,
               lastTeardownEventEpoch, lastTeardownTargetEpoch>>

\* Async transport callback (onError / detach) from an earlier or current connection arrives
ReceiveTransportEvent ==
  \E ev \in inFlightTransportEvents :
    /\ inFlightTransportEvents' = inFlightTransportEvents \ {ev}
    /\ IF FixEnabled /\ Mutation /= "mut_no_stale_transport"
       THEN
         IF ev.epoch /= clientEpoch
         THEN
           \* Fixed: epoch gate drops stale onError/detach without clobbering active transport or sender
           UNCHANGED <<netPath, boundPath, clientState, wasAdmitted, clientEpoch,
                        reconnectAttempts, transportAlive, senderAttached, senderEpoch,
                        inFlightPkts, decoderEpoch, waitingForIDR, firstFrameRendered,
                        hasBridgeSnapshot, liveLayerRevealed, watchdogStep, cardShell,
                        lastTeardownEventEpoch, lastTeardownTargetEpoch>>
         ELSE IF ev.kind = "onError" /\ clientState \in {"connecting", "streaming"} /\ transportAlive
         THEN
           \* Current-epoch transport error tears down cleanly
           /\ transportAlive' = FALSE
           /\ senderAttached' = FALSE
           /\ senderEpoch' = 0
           /\ lastTeardownEventEpoch' = ev.epoch
           /\ lastTeardownTargetEpoch' = clientEpoch
           /\ hasBridgeSnapshot' = (hasBridgeSnapshot \/ firstFrameRendered)
           /\ liveLayerRevealed' = FALSE
           /\ firstFrameRendered' = FALSE
           /\ waitingForIDR' = TRUE
           /\ IF clientEpoch < MaxEpoch /\ reconnectAttempts < MaxReconnectAttempts
              THEN
                /\ clientState' = IF wasAdmitted THEN "reconnecting" ELSE "connecting"
                /\ reconnectAttempts' = reconnectAttempts + 1
                /\ clientEpoch' = clientEpoch + 1
                /\ decoderEpoch' = clientEpoch + 1
                /\ watchdogStep' = 0
                /\ cardShell' = IF wasAdmitted THEN "unified_reconnecting" ELSE "unified_connecting"
              ELSE
                /\ clientState' = "failed"
                /\ cardShell' = "unified_failed"
                /\ UNCHANGED <<clientEpoch, reconnectAttempts, decoderEpoch, watchdogStep>>
           /\ UNCHANGED <<netPath, boundPath, wasAdmitted, inFlightPkts>>
         ELSE
           UNCHANGED <<netPath, boundPath, clientState, wasAdmitted, clientEpoch,
                        reconnectAttempts, transportAlive, senderAttached, senderEpoch,
                        inFlightPkts, decoderEpoch, waitingForIDR, firstFrameRendered,
                        hasBridgeSnapshot, liveLayerRevealed, watchdogStep, cardShell,
                        lastTeardownEventEpoch, lastTeardownTargetEpoch>>
       ELSE
         \* Unguarded (Buggy or Mutation="mut_no_stale_transport"): stale callback clobbers current epoch
         IF clientState = "streaming" /\ transportAlive
         THEN
           IF ev.kind = "detach"
           THEN
             \* Stale detach lobotomizes active OrderedFrameSender on current epoch
             /\ senderAttached' = FALSE
             /\ senderEpoch' = 0
             /\ UNCHANGED <<netPath, boundPath, clientState, wasAdmitted, clientEpoch,
                          reconnectAttempts, transportAlive, inFlightPkts,
                          decoderEpoch, waitingForIDR, firstFrameRendered,
                          hasBridgeSnapshot, liveLayerRevealed, watchdogStep,
                          cardShell, lastTeardownEventEpoch, lastTeardownTargetEpoch>>
           ELSE
             \* Stale onError tears down healthy active connection
             /\ transportAlive' = FALSE
             /\ senderAttached' = FALSE
             /\ senderEpoch' = 0
             /\ lastTeardownEventEpoch' = ev.epoch
             /\ lastTeardownTargetEpoch' = clientEpoch
             /\ hasBridgeSnapshot' = (hasBridgeSnapshot \/ firstFrameRendered)
             /\ liveLayerRevealed' = FALSE
             /\ firstFrameRendered' = FALSE
             /\ waitingForIDR' = TRUE
             /\ IF clientEpoch < MaxEpoch /\ reconnectAttempts < MaxReconnectAttempts
                THEN
                  /\ clientState' = "reconnecting"
                  /\ reconnectAttempts' = reconnectAttempts + 1
                  /\ clientEpoch' = clientEpoch + 1
                  /\ decoderEpoch' = clientEpoch + 1
                  /\ watchdogStep' = 0
                  /\ cardShell' = "unified_reconnecting"
                ELSE
                  /\ clientState' = "failed"
                  /\ cardShell' = "unified_failed"
                  /\ UNCHANGED <<clientEpoch, reconnectAttempts, decoderEpoch, watchdogStep>>
             /\ UNCHANGED <<netPath, boundPath, wasAdmitted, inFlightPkts>>
         ELSE
           UNCHANGED <<netPath, boundPath, clientState, wasAdmitted, clientEpoch,
                        reconnectAttempts, transportAlive, senderAttached, senderEpoch,
                        inFlightPkts, decoderEpoch, waitingForIDR, firstFrameRendered,
                        hasBridgeSnapshot, liveLayerRevealed, watchdogStep, cardShell,
                        lastTeardownEventEpoch, lastTeardownTargetEpoch>>

\* Reconnect succeeds once network is online
ReconnectComplete ==
  /\ clientState = "reconnecting"
  /\ netPath \in OnlinePaths
  /\ clientState' = "streaming"
  /\ boundPath' = netPath
  /\ transportAlive' = TRUE
  /\ senderAttached' = TRUE
  /\ senderEpoch' = clientEpoch
  /\ cardShell' = "none"
  /\ IF FixEnabled
     THEN
       /\ inFlightPkts' = inFlightPkts \cup {[epoch |-> clientEpoch, isIDR |-> TRUE]}
       /\ watchdogStep' = IF Mutation = "mut_typeok" THEN watchdogStep ELSE 0
     ELSE
       /\ inFlightPkts' = inFlightPkts \cup {[epoch |-> clientEpoch, isIDR |-> FALSE]}
       /\ UNCHANGED watchdogStep
  /\ UNCHANGED <<netPath, wasAdmitted, clientEpoch, reconnectAttempts,
               inFlightTransportEvents, decoderEpoch, waitingForIDR,
               firstFrameRendered, hasBridgeSnapshot, liveLayerRevealed,
               lastTeardownEventEpoch, lastTeardownTargetEpoch>>

\* Post-reconnect first-frame watchdog runs when streaming without decoded new-epoch frame
FirstFrameWatchdogTick ==
  /\ FixEnabled
  /\ clientState = "streaming"
  /\ transportAlive
  /\ IF Mutation = "mut_failed_hides_live"
     THEN (clientEpoch = MaxEpoch \/ reconnectAttempts = MaxReconnectAttempts)
     ELSE ~firstFrameRendered
  /\ IF Mutation = "mut_typeok" THEN TRUE ELSE watchdogStep < MaxWatchdog
  /\ watchdogStep' = watchdogStep + 1
  /\ IF watchdogStep + 1 < MaxWatchdog
     THEN
       /\ inFlightPkts' = inFlightPkts \cup {[epoch |-> clientEpoch, isIDR |-> TRUE]}
       /\ UNCHANGED <<clientState, clientEpoch, reconnectAttempts, transportAlive,
                    senderAttached, senderEpoch, inFlightTransportEvents,
                    decoderEpoch, waitingForIDR, firstFrameRendered,
                    liveLayerRevealed, cardShell, lastTeardownEventEpoch,
                    lastTeardownTargetEpoch>>
     ELSE IF clientEpoch < MaxEpoch /\ reconnectAttempts < MaxReconnectAttempts
     THEN
       /\ clientState' = "reconnecting"
       /\ reconnectAttempts' = reconnectAttempts + 1
       /\ transportAlive' = FALSE
       /\ senderAttached' = FALSE
       /\ senderEpoch' = 0
       /\ lastTeardownEventEpoch' = clientEpoch
       /\ lastTeardownTargetEpoch' = clientEpoch
       /\ inFlightTransportEvents' =
            inFlightTransportEvents \cup {
              [epoch |-> clientEpoch, kind |-> "onError"],
              [epoch |-> clientEpoch, kind |-> "detach"]
            }
       /\ clientEpoch' = clientEpoch + 1
       /\ decoderEpoch' = clientEpoch + 1
       /\ waitingForIDR' = TRUE
       /\ cardShell' = "unified_reconnecting"
       /\ UNCHANGED <<inFlightPkts, firstFrameRendered, liveLayerRevealed>>
     ELSE
       /\ clientState' = "failed"
       /\ transportAlive' = FALSE
       /\ senderAttached' = FALSE
       /\ senderEpoch' = 0
       /\ lastTeardownEventEpoch' = clientEpoch
       /\ lastTeardownTargetEpoch' = clientEpoch
       /\ inFlightTransportEvents' =
            inFlightTransportEvents \cup {
              [epoch |-> clientEpoch, kind |-> "onError"],
              [epoch |-> clientEpoch, kind |-> "detach"]
            }
       /\ cardShell' = "unified_failed"
       /\ IF Mutation = "mut_failed_hides_live"
          THEN UNCHANGED <<firstFrameRendered, liveLayerRevealed, waitingForIDR>>
          ELSE
            /\ firstFrameRendered' = FALSE
            /\ liveLayerRevealed' = FALSE
            /\ waitingForIDR' = TRUE
       /\ UNCHANGED <<inFlightPkts, clientEpoch, reconnectAttempts, decoderEpoch>>
  /\ UNCHANGED <<netPath, boundPath, wasAdmitted, hasBridgeSnapshot>>

\* Reconnect exhausts budget or initial connect fails
ReconnectExhaustedOrFailed ==
  /\ clientState \in {"connecting", "reconnecting"}
  /\ (clientEpoch = MaxEpoch \/ reconnectAttempts = MaxReconnectAttempts)
  /\ clientState' = "failed"
  /\ transportAlive' = FALSE
  /\ senderAttached' = FALSE
  /\ senderEpoch' = 0
  /\ IF FixEnabled
     THEN
       /\ cardShell' = "unified_failed"
       /\ liveLayerRevealed' = FALSE
       /\ firstFrameRendered' = FALSE
       /\ waitingForIDR' = TRUE
     ELSE
       /\ cardShell' = IF wasAdmitted THEN "missing" ELSE "unified_failed"
       /\ UNCHANGED <<liveLayerRevealed, firstFrameRendered, waitingForIDR>>
  /\ UNCHANGED <<netPath, boundPath, wasAdmitted, clientEpoch, reconnectAttempts,
               inFlightPkts, inFlightTransportEvents, decoderEpoch,
               hasBridgeSnapshot, watchdogStep, lastTeardownEventEpoch,
               lastTeardownTargetEpoch>>

\* User clicks Retry inside unified failure card.
\* Bounded finite-model assumption: clientEpoch increments monotonically up to MaxEpoch
\* (it is NOT reset to 1, and inFlightPkts / inFlightTransportEvents are NOT cleared,
\* so pre-failure stale callbacks/packets remain subject to epoch isolation checks).
UserRetryFromFailed ==
  /\ clientState = "failed"
  /\ netPath \in OnlinePaths
  /\ clientEpoch < MaxEpoch
  /\ clientState' = IF wasAdmitted THEN "reconnecting" ELSE "connecting"
  /\ clientEpoch' = clientEpoch + 1
  /\ decoderEpoch' = clientEpoch + 1
  /\ reconnectAttempts' = 0
  /\ waitingForIDR' = TRUE
  /\ firstFrameRendered' = FALSE
  /\ liveLayerRevealed' = FALSE
  /\ transportAlive' = IF wasAdmitted THEN FALSE ELSE TRUE
  /\ senderAttached' = IF wasAdmitted THEN FALSE ELSE TRUE
  /\ senderEpoch' = IF wasAdmitted THEN 0 ELSE clientEpoch + 1
  /\ watchdogStep' = 0
  /\ cardShell' = IF wasAdmitted THEN "unified_reconnecting" ELSE "unified_connecting"
  /\ UNCHANGED <<netPath, boundPath, wasAdmitted, inFlightPkts,
               inFlightTransportEvents, hasBridgeSnapshot,
               lastTeardownEventEpoch, lastTeardownTargetEpoch>>

Next ==
  \/ InitialSessionReady
  \/ HostEmitPFrame
  \/ HostEmitIDR
  \/ ReceiveVideoPacket
  \/ \E p \in Paths : NetPathSwitch(p)
  \/ TransportSocketTimeout
  \/ TransportDropDetected
  \/ ReceiveTransportEvent
  \/ ReconnectComplete
  \/ FirstFrameWatchdogTick
  \/ ReconnectExhaustedOrFailed
  \/ UserRetryFromFailed

Spec == Init /\ [][Next]_vars

\* ---- Invariants ----

\* 1. TypeOK: exact domain bounds for all state variables.

\* 2. Unified connection/reconnecting/failure card invariant:
\*    Connecting, reconnecting, and failed states always render the unified card shell.
UnifiedConnectionCardInvariant ==
  cardShell = ExpectedUnifiedCard(clientState)

\* 3. No stale-epoch poisoning:
\*    Whenever liveLayerRevealed or firstFrameRendered is true, decoderEpoch must match clientEpoch
\*    and decoder must not be waiting for an IDR.
NoStaleEpochPoisoning ==
  (liveLayerRevealed \/ firstFrameRendered) =>
    (decoderEpoch = clientEpoch /\ ~waitingForIDR)

\* 4. No black-screen dead state:
\*    liveLayerRevealed is never true before firstFrameRendered in current epoch, and in fixed mode
\*    streaming always has an alive transport.
NoBlackScreenDeadState ==
  /\ (liveLayerRevealed => firstFrameRendered)
  /\ (FixEnabled /\ clientState = "streaming" => transportAlive)

\* 5. Failed hides live layer (independent from UnifiedConnectionCardInvariant):
\*    Entering failed state never leaves liveLayerRevealed or firstFrameRendered active.
FailedHidesLiveLayer ==
  (clientState = "failed") => (~liveLayerRevealed /\ ~firstFrameRendered)

\* 6. No stale transport teardown:
\*    Active streaming transport always has an attached sender matching clientEpoch, and no teardown
\*    is ever triggered by an event from a mismatched epoch.
NoStaleTransportTeardown ==
  /\ (clientState = "streaming" /\ transportAlive) =>
       (senderAttached /\ senderEpoch = clientEpoch)
  /\ lastTeardownEventEpoch = lastTeardownTargetEpoch

====
