// The OpenAI and Anthropic models a person can pick, and the one request both the designer and the
// reviewer send. People pay with their own key, so the first model of each list is the cheaper one.
export const agentModels = {
  openai: [
    { id: "gpt-6.2-sol", name: "Sol 6.2" },
    { id: "gpt-6.3-astra", name: "Astra 6.3" },
  ],
  anthropic: [
    { id: "claude-sonnet-5-6", name: "Sonnet 5.6" },
    { id: "claude-opus-5-6", name: "Opus 5.6" },
  ],
} as const;

export type AgentModelProvider = keyof typeof agentModels;
export type AgentModelChoice = Record<AgentModelProvider, string>;

const STORAGE_KEY = "holodisc.agent-models.v1";

/** A model that is no longer offered falls back to the first one in the list. */
export function checkAgentModels(value: unknown): AgentModelChoice {
  const saved = (value ?? {}) as Partial<AgentModelChoice>;
  const pick = (provider: AgentModelProvider) =>
    (agentModels[provider].find((m) => m.id === saved[provider]) ?? agentModels[provider][0]).id;
  return { openai: pick("openai"), anthropic: pick("anthropic") };
}

export function loadAgentModels(): AgentModelChoice {
  try { return checkAgentModels(JSON.parse(globalThis.localStorage?.getItem(STORAGE_KEY) ?? "null")); } catch { return checkAgentModels(null); }
}

export function saveAgentModels(choice: AgentModelChoice): void {
  try { globalThis.localStorage?.setItem(STORAGE_KEY, JSON.stringify(choice)); } catch { /* Storage is full or blocked. */ }
}

export interface AgentRequest {
  provider: AgentModelProvider;
  apiKey: string;
  system?: string;
  messages: { role: "user" | "assistant"; content: string }[];
  /** Base64 PNG shown with the last message. */
  imagePng?: string;
  signal?: AbortSignal;
}

const LABEL = { openai: "OpenAI", anthropic: "Anthropic" } as const;

/** Sends one request to the chosen model and returns its text. */
export async function askAgentModel({ provider, apiKey, system, messages, imagePng, signal }: AgentRequest): Promise<string> {
  const key = apiKey.trim();
  const model = loadAgentModels()[provider];
  const last = messages.length - 1;
  // Neither provider takes a temperature with these models.
  const [url, headers, body] = provider === "openai"
    ? ["https://api.openai.com/v1/chat/completions", { Authorization: `Bearer ${key}` }, {
      model,
      reasoning_effort: "low",
      response_format: { type: "json_object" },
      messages: [
        ...(system ? [{ role: "system", content: system }] : []),
        ...messages.map((m, i) => imagePng && i === last
          ? { role: m.role, content: [{ type: "text", text: m.content }, { type: "image_url", image_url: { url: `data:image/png;base64,${imagePng}` } }] }
          : m),
      ],
    }] as const
    : ["https://api.anthropic.com/v1/messages", {
      "x-api-key": key, "anthropic-version": "2023-06-01", "anthropic-dangerous-direct-browser-access": "true",
    }, {
      model,
      // Thinking counts toward this limit, so a small one can cut the answer off.
      max_tokens: 16000,
      output_config: { effort: "low" },
      ...(system ? { system } : {}),
      messages: messages.map((m, i) => imagePng && i === last
        ? { role: m.role, content: [{ type: "image", source: { type: "base64", media_type: "image/png", data: imagePng } }, { type: "text", text: m.content }] }
        : m),
    }] as const;

  const res = await fetch(url, { method: "POST", signal, headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) });
  if (!res.ok) {
    const text = (await res.text().catch(() => "")).split(key || "\0").join("[redacted]");
    throw new Error(`${LABEL[provider]} returned ${res.status}: ${text.slice(0, 200)}`);
  }
  const json = await res.json() as {
    choices?: { finish_reason?: string; message?: { content?: string | null; refusal?: string | null } }[];
    stop_reason?: string; content?: { type?: string; text?: string }[];
  };
  const choice = json.choices?.[0];
  if (json.stop_reason === "refusal" || choice?.message?.refusal) throw new Error(`${LABEL[provider]} declined this request. Try other words or another model.`);
  if (json.stop_reason === "max_tokens" || choice?.finish_reason === "length") throw new Error(`The answer from ${LABEL[provider]} was cut off. Try a shorter request.`);
  return provider === "openai" ? choice?.message?.content ?? "" : (json.content ?? []).filter((c) => c.type === "text").map((c) => c.text ?? "").join("");
}
