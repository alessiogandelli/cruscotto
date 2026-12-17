"""Playground chat: plain conversation through any registered provider.

This is deliberately separate from the Copilot (ai.prepare_chat): the Playground
never injects the machine snapshot, never adds the dashboard system prompt and
has no diagnose/explain modes. It only validates the request, picks the chosen
provider/model and opens the upstream stream.
"""
import ai
import providers


def _number(payload, key, default, low, high):
    try:
        value = float(payload.get(key, default))
    except (TypeError, ValueError):
        value = default
    return max(low, min(high, value))


def prepare_playground_chat(payload):
    """Validate a plain chat request and return (streaming response, info)."""
    provider = providers.get_provider(str(payload.get("provider") or "omlx"))
    if not provider.get("available"):
        raise ai.AIError(provider.get("error") or "%s is not available." % provider.get("name"), 503)

    messages = ai._clean_messages(payload.get("messages"))
    if not messages or messages[-1].get("role") != "user":
        raise ai.AIError("The last message must be from the user.", 400)

    system = payload.get("system")
    if isinstance(system, str) and system.strip():
        messages = [{"role": "system", "content": system.strip()[:8000]}] + messages

    requested = payload.get("model")
    requested = requested.strip() if isinstance(requested, str) and requested.strip() else None
    kind = provider.get("kind")
    model_ids = provider.get("models") or []

    if kind == "omlx":
        if requested and requested not in model_ids:
            raise ai.AIError("Model %s is not available on oMLX." % requested, 400)
        chosen = requested or ai.choose_model(None)
        if not chosen:
            raise ai.AIError("No usable model is installed in oMLX.", 503)
    else:
        if requested and model_ids and requested not in model_ids:
            raise ai.AIError("Model %s is not served by %s." % (requested, provider.get("name")), 400)
        chosen = requested or provider.get("default_model")
        if not chosen:
            raise ai.AIError("%s reports no models." % provider.get("name"), 503)

    body = {
        "model": chosen,
        "messages": messages,
        "stream": True,
        "temperature": _number(payload, "temperature", 0.7, 0.0, 2.0),
        "top_p": 0.95,
        "max_tokens": int(_number(payload, "max_tokens", 1024, 1, 8192)),
    }
    if kind in ("omlx", "openai"):
        body["stream_options"] = {"include_usage": True}
    if kind == "omlx":
        body["chat_template_kwargs"] = {"enable_thinking": bool(payload.get("thinking", False))}

    response = ai.open_chat_stream(provider.get("base_url"), providers.provider_key(provider), body, timeout=600)
    return response, {
        "model": chosen,
        "provider": provider.get("id"),
        "provider_name": provider.get("name"),
    }
