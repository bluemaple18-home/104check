"""共用唯讀阻擋政策；不修改 state、不啟動流程。"""
import json
import sys

PRE_CLICK_REASONS = frozenset({"home_tab_unavailable", "calendar_baseline_not_ready", "calendar_probe_error"})
PRE_CLICK_RETRY_LIMIT = 3


def block_reason(state, today, event, include_unknown=True):
    if state.get("date") != today:
        return ""
    scope = event.capitalize()
    reason = state.get("automationBlockedReason")
    if reason in ("calendar_baseline_not_ready", "calendar_probe_error"):
        at = state.get("automationBlockedAt")
        matches = [e for e in ("arrive", "leave") if isinstance(at, str) and at and state.get("last" + e.capitalize() + "AttemptAt") == at]
        if len(matches) == 1 and matches[0] != event:
            reason = None
    if not reason:
        reason = state.get("automationBlocked" + scope + "Reason")
        count = state.get("preClickFailureCount" + scope)
        # 只有新版明確落盤的點擊前失敗可有限重試；舊鎖、無效計數都維持停止。
        if reason in PRE_CLICK_REASONS and type(count) is int and 0 < count < PRE_CLICK_RETRY_LIMIT:
            reason = None
    if include_unknown and not reason and state.get("punchOutcomeUnknown" + scope) is True:
        reason = "punch_outcome_unknown"
    return str(reason or "")


if __name__ == "__main__":
    try:
        with open(sys.argv[1], encoding="utf-8") as handle:
            state = json.load(handle)
    except (OSError, ValueError):
        state = {}
    reason = block_reason(state, sys.argv[2], sys.argv[3], "--preflight-only" not in sys.argv[4:])
    if not reason and "--completed" in sys.argv[4:] and state.get("date") == sys.argv[2] and state.get("didLeave") is True:
        reason = "already_completed"
    print(reason)
