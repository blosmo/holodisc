import { afterEach, describe, expect, it, vi } from "vitest";
import { askAgentModel, checkAgentModels } from "./agentModels";

const answer = (json: unknown, status = 200) => {
  const fetched = vi.fn(async (_url: string, _init: RequestInit) => new Response(JSON.stringify(json), { status }));
  vi.stubGlobal("fetch", fetched);
  return () => JSON.parse(String(fetched.mock.calls[0][1].body));
};
const ask = (provider: "openai" | "anthropic", imagePng?: string) =>
  askAgentModel({ provider, apiKey: "secret-key-1", system: "S", messages: [{ role: "user", content: "Q" }], imagePng });

afterEach(() => vi.unstubAllGlobals());

describe("agent models", () => {
  it("replaces a saved model that is no longer offered", () => {
    expect(checkAgentModels({ openai: "gpt-6.3-astra", anthropic: "claude-sonnet-4-5" }))
      .toEqual({ openai: "gpt-6.3-astra", anthropic: "claude-sonnet-5-6" });
    expect(checkAgentModels(null)).toEqual({ openai: "gpt-6.2-sol", anthropic: "claude-sonnet-5-6" });
  });

  it("reads the text after a thinking block and sends no temperature", async () => {
    const body = answer({ stop_reason: "end_turn", content: [{ type: "thinking", thinking: "" }, { type: "text", text: "{}" }] });
    expect(await ask("anthropic", "AAAA")).toBe("{}");
    expect(body()).not.toHaveProperty("temperature");
    expect(body().messages[0].content[0].source.data).toBe("AAAA");
  });

  it("explains a refusal and a cut-off answer", async () => {
    answer({ stop_reason: "refusal", content: [] });
    await expect(ask("anthropic")).rejects.toThrow(/declined/);
    answer({ choices: [{ finish_reason: "length", message: { content: "{" } }] });
    await expect(ask("openai")).rejects.toThrow(/cut off/);
  });

  it("keeps the key out of an error", async () => {
    answer({ error: "bad key secret-key-1" }, 401);
    await expect(ask("openai")).rejects.toThrow(/401.*\[redacted\]/);
  });
});
