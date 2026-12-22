---- MODULE SessionNetworkReconnect_reach ----
EXTENDS SessionNetworkReconnect

\* Read-only ghost observers for reachability verification.
\* Does not alter any guard, variable, or transition relation of SessionNetworkReconnect.

VARIABLES
  obsWifiToCellRecovered,
  obsFailedRetryRecovered,
  obsStalePktDropped,
  obsStaleOnErrorDropped,
  obsStaleDetachDropped,
  obsSocketTimeoutRecovered

reachVars == <<
  obsWifiToCellRecovered,
  obsFailedRetryRecovered,
  obsStalePktDropped,
  obsStaleOnErrorDropped,
  obsStaleDetachDropped,
  obsSocketTimeoutRecovered
>>

ReachInit ==
  /\ Init
  /\ obsWifiToCellRecovered = FALSE
  /\ obsFailedRetryRecovered = FALSE
  /\ obsStalePktDropped = FALSE
  /\ obsStaleOnErrorDropped = FALSE
  /\ obsStaleDetachDropped = FALSE
  /\ obsSocketTimeoutRecovered = FALSE

ReachNext ==
  /\ Next
  /\ obsWifiToCellRecovered' =
       (obsWifiToCellRecovered \/
         (wasAdmitted /\ boundPath = "wifi" /\ boundPath' = "cell"))
  /\ obsFailedRetryRecovered' =
       (obsFailedRetryRecovered \/
         (wasAdmitted /\ clientState = "failed" /\ clientState' = "reconnecting"))
  /\ obsStalePktDropped' =
       (obsStalePktDropped \/
         (clientState = "streaming" /\ clientState' = "streaming" /\
          clientEpoch' = clientEpoch /\
          \E pkt \in (inFlightPkts \ inFlightPkts') : pkt.epoch /= clientEpoch))
  /\ obsStaleOnErrorDropped' =
       (obsStaleOnErrorDropped \/
         (clientState = "streaming" /\ transportAlive /\
          clientState' = "streaming" /\ transportAlive' /\
          senderAttached' /\ clientEpoch' = clientEpoch /\
          \E ev \in (inFlightTransportEvents \ inFlightTransportEvents') :
            ev.epoch /= clientEpoch /\ ev.kind = "onError"))
  /\ obsStaleDetachDropped' =
       (obsStaleDetachDropped \/
         (clientState = "streaming" /\ transportAlive /\
          clientState' = "streaming" /\ transportAlive' /\
          senderAttached' /\ clientEpoch' = clientEpoch /\
          \E ev \in (inFlightTransportEvents \ inFlightTransportEvents') :
            ev.epoch /= clientEpoch /\ ev.kind = "detach"))
  /\ obsSocketTimeoutRecovered' =
       (obsSocketTimeoutRecovered \/
         (wasAdmitted /\ netPath' = netPath /\
          clientState = "streaming" /\ clientState' = "reconnecting" /\
          ~transportAlive' /\ cardShell' = "unified_reconnecting"))

ReachSpec == ReachInit /\ [][ReachNext]_<<vars, reachVars>>

ReachObserverTypeOK ==
  /\ obsWifiToCellRecovered \in BOOLEAN
  /\ obsFailedRetryRecovered \in BOOLEAN
  /\ obsStalePktDropped \in BOOLEAN
  /\ obsStaleOnErrorDropped \in BOOLEAN
  /\ obsStaleDetachDropped \in BOOLEAN
  /\ obsSocketTimeoutRecovered \in BOOLEAN

\* Negated reachability targets (TLC counterexample = witness trace):
ReachNotWifiToCell ==
  ~(obsWifiToCellRecovered /\ clientState = "streaming" /\ boundPath = "cell" /\ liveLayerRevealed)

ReachNotFailedRetryRecovered ==
  ~(obsFailedRetryRecovered /\ clientState = "streaming" /\ liveLayerRevealed)

ReachNotStalePktDrop ==
  ~obsStalePktDropped

ReachNotStaleTransportDrop ==
  ~(obsStaleOnErrorDropped /\ obsStaleDetachDropped /\
    clientState = "streaming" /\ transportAlive /\ senderAttached)

ReachNotSocketTimeoutRecovered ==
  ~(obsSocketTimeoutRecovered /\ clientState = "streaming" /\ liveLayerRevealed)

====
