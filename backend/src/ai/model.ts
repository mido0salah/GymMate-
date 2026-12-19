import Anthropic from "@anthropic-ai/sdk";

/**
 * One structured call to a language model. Features describe the JSON they
 * want (a JSON schema for the model, a parser for us) and never see the SDK,
 * so tests can swap in a fake.
 */
export interface JsonCall<T> {
  system: string;
  user: string;
  /** JSON schema for structured output (objects need additionalProperties: false). */
  schema: Record<string, unknown>;
  /** Validates and narrows the parsed JSON; throw to reject it. */
  parse: (value: unknown) => T;
  maxTokens: number;
  effort: "low" | "medium" | "high";
  /** A photo sent with the text (base64, no data: prefix). */
  image?: { mediaType: "image/jpeg" | "image/png" | "image/webp"; data: string };
}

export interface JsonResult<T> {
  data: T;
  model: string;
  inputTokens: number;
  outputTokens: number;
}

export interface AiModel {
  readonly name: string;
  json<T>(call: JsonCall<T>): Promise<JsonResult<T>>;
}

/** The model declined (safety). Not retried. */
export class AiRefused extends Error {}
/** The model answered but not in the shape we asked for. */
export class AiInvalidOutput extends Error {}

/**
 * Claude through the Messages API, with structured outputs and the server-side
 * refusal fallback. Thinking is adaptive (always on for this model); effort
 * controls depth and cost.
 */
export class ClaudeModel implements AiModel {
  private readonly client: Anthropic;
  constructor(apiKey: string, readonly name: string, client?: Anthropic) {
    this.client = client ?? new Anthropic({ apiKey, maxRetries: 2, timeout: 120_000 });
  }

  async json<T>(call: JsonCall<T>): Promise<JsonResult<T>> {
    const res = await this.client.beta.messages.create({
      model: this.name,
      max_tokens: call.maxTokens,
      system: call.system,
      messages: [{
        role: "user",
        content: call.image
          ? [{ type: "image", source: { type: "base64", media_type: call.image.mediaType, data: call.image.data } }, { type: "text", text: call.user }]
          : call.user,
      }],
      output_config: { effort: call.effort, format: { type: "json_schema", schema: call.schema } },
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default",
    });
    if (res.stop_reason === "refusal") throw new AiRefused(res.stop_details?.category ?? "refused");
    if (res.stop_reason === "max_tokens") throw new AiInvalidOutput("The answer was cut off");
    const text = res.content.flatMap((b) => (b.type === "text" ? [b.text] : [])).join("");
    let value: unknown;
    try {
      value = JSON.parse(text);
    } catch {
      throw new AiInvalidOutput("The answer wasn't valid JSON");
    }
    let data: T;
    try {
      data = call.parse(value);
    } catch (e) {
      throw new AiInvalidOutput(`The answer didn't match: ${(e as Error).message.slice(0, 200)}`);
    }
    return { data, model: res.model, inputTokens: res.usage.input_tokens, outputTokens: res.usage.output_tokens };
  }
}
