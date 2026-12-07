import {
  app,
  HttpRequest,
  HttpResponseInit,
  InvocationContext,
} from "@azure/functions";
import { classifyPasswordRequest } from "../agent";

interface EmailPayload {
  subject?: string;
  body?: string;
  from?: string;
  text?: string;
  message?: string;
  email?: string;
  input?: string;
  content?: string;
}

function stripHtml(value: string): string {
  return value
    .replace(/<style[\s\S]*?<\/style>/gi, " ")
    .replace(/<script[\s\S]*?<\/script>/gi, " ")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/gi, " ")
    .replace(/\s+/g, " ")
    .trim();
}

async function extractInputText(request: HttpRequest): Promise<string> {
  const queryText = request.query.get("text")?.trim();
  if (queryText) {
    return queryText;
  }

  const rawBody = (await request.text()).trim();
  if (!rawBody) {
    return "";
  }

  const contentType = request.headers.get("content-type")?.toLowerCase() ?? "";
  if (contentType.includes("application/json") || rawBody.startsWith("{")) {
    try {
      const payload = JSON.parse(rawBody) as EmailPayload;
      const parts: string[] = [];

      if (payload.from) {
        parts.push(`From: ${payload.from}`);
      }
      if (payload.subject) {
        parts.push(`Subject: ${payload.subject}`);
      }

      const mainText =
        payload.body ??
        payload.text ??
        payload.message ??
        payload.email ??
        payload.input ??
        payload.content;

      if (typeof mainText === "string" && mainText.trim()) {
        parts.push(stripHtml(mainText));
      }

      if (parts.length > 0) {
        return parts.join("\n").trim();
      }
    } catch {
      // Fall through and treat body as plain text
    }
  }

  return stripHtml(rawBody);
}

export async function classifyPasswordRequestHandler(
  request: HttpRequest,
  context: InvocationContext
): Promise<HttpResponseInit> {
  try {
    const inputText = await extractInputText(request);

    if (!inputText) {
      return {
        status: 400,
        headers: { "Content-Type": "text/plain; charset=utf-8" },
        body: "Missing input text. Provide email text in the request body (plain text or JSON with 'subject'/'body'/'text').",
      };
    }

    context.log(`Classifying email input (${inputText.length} chars)`);
    const decision = await classifyPasswordRequest(inputText, (msg) =>
      context.log(msg)
    );
    context.log(`Classification result: ${decision}`);

    return {
      status: 200,
      headers: { "Content-Type": "text/plain; charset=utf-8" },
      body: decision,
    };
  } catch (error) {
    context.error("Failed to classify password request:", error);
    return {
      status: 500,
      headers: { "Content-Type": "text/plain; charset=utf-8" },
      body: "Internal error while classifying input.",
    };
  }
}

app.http("classifyPasswordRequest", {
  route: "classify-password-request",
  methods: ["GET", "POST"],
  authLevel: "function",
  handler: classifyPasswordRequestHandler,
});
