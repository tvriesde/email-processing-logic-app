import { AIProjectClient } from "@azure/ai-projects";
import { DefaultAzureCredential } from "@azure/identity";

export type ClassificationResult = "YES" | "NO";

const AGENT_INSTRUCTIONS = [
  "You are a strict email classification agent.",
  "Your sole task is to determine whether the provided text represents a user requesting a password reset, password recovery, password unlock, or a new password.",
  "Respond with ONLY a single word: YES or NO.",
  "- Respond YES if the sender is asking to reset, recover, change, unlock, or obtain a password (e.g., forgot password, locked out, password expired, need password reset).",
  "- Respond NO for everything else (including security alerts, phishing warnings, newsletters, general IT support unrelated to passwords, or automated password notifications that are not a user requesting a password).",
  "Do not include any explanation, punctuation, quotes, or extra text. Output strictly YES or NO.",
].join("\n");

interface AgentConfig {
  projectEndpoint: string;
  modelDeployment: string;
  agentName: string;
}

function getConfig(): AgentConfig {
  const projectEndpoint = process.env.FOUNDRY_PROJECT_ENDPOINT?.trim();
  const modelDeployment =
    process.env.FOUNDRY_MODEL_DEPLOYMENT?.trim() || "gpt-6.2-sol";
  const agentName =
    process.env.FOUNDRY_AGENT_NAME?.trim() || "password-request-classifier";

  if (!projectEndpoint) {
    throw new Error(
      "Missing required environment variable: FOUNDRY_PROJECT_ENDPOINT"
    );
  }

  return { projectEndpoint, modelDeployment, agentName };
}

interface AgentRef {
  name: string;
  version: string;
}

let cachedClient: AIProjectClient | undefined;
let agentReadyPromise: Promise<AgentRef> | undefined;

function getProjectClient(projectEndpoint: string): AIProjectClient {
  if (!cachedClient) {
    const managedIdentityClientId = process.env.AZURE_CLIENT_ID?.trim();
    const credential = managedIdentityClientId
      ? new DefaultAzureCredential({ managedIdentityClientId })
      : new DefaultAzureCredential();

    cachedClient = new AIProjectClient(projectEndpoint, credential);
  }
  return cachedClient;
}

async function ensureAgent(
  project: AIProjectClient,
  config: AgentConfig
): Promise<AgentRef> {
  if (!agentReadyPromise) {
    agentReadyPromise = (async () => {
      const agent = await project.agents.createVersion(config.agentName, {
        kind: "prompt",
        model: config.modelDeployment,
        instructions: AGENT_INSTRUCTIONS,
      });

      if (!agent.name || !agent.version) {
        throw new Error("Foundry did not return an agent name and version.");
      }

      return { name: agent.name, version: agent.version };
    })().catch((err) => {
      agentReadyPromise = undefined;
      throw err;
    });
  }

  return agentReadyPromise;
}

function extractOutputText(response: unknown): string {
  if (!response || typeof response !== "object") {
    return "";
  }
  const resp = response as {
    output_text?: unknown;
    output?: Array<{
      type?: string;
      content?: Array<{ type?: string; text?: string }>;
    }>;
  };
  if (typeof resp.output_text === "string" && resp.output_text.trim()) {
    return resp.output_text;
  }
  if (Array.isArray(resp.output)) {
    const texts: string[] = [];
    for (const item of resp.output) {
      if (Array.isArray(item.content)) {
        for (const part of item.content) {
          if (typeof part.text === "string" && part.text.trim()) {
            texts.push(part.text);
          }
        }
      }
    }
    return texts.join("\n").trim();
  }
  return "";
}

function normalizeDecision(rawOutput: string): ClassificationResult {
  const upper = rawOutput.trim().toUpperCase();
  const cleaned = upper.replace(/[^A-Z]/g, "");
  if (cleaned === "YES" || /\bYES\b/.test(upper)) {
    return "YES";
  }
  return "NO";
}

export async function classifyPasswordRequest(
  emailText: string,
  log?: (message: string) => void
): Promise<ClassificationResult> {
  const config = getConfig();
  const project = getProjectClient(config.projectEndpoint);
  const agent = await ensureAgent(project, config);

  const openai = project.getOpenAIClient();
  const conversation = await openai.conversations.create();

  let outputText = "";
  try {
    const response = await openai.responses.create(
      {
        conversation: conversation.id,
        input: emailText,
      },
      {
        body: {
          agent_reference: {
            name: agent.name,
            version: agent.version,
            type: "agent_reference",
          },
        },
      } as Record<string, unknown>
    );

    outputText = extractOutputText(response);
    log?.(
      `Foundry agent response: rawOutput=${JSON.stringify(outputText)}, summary=${JSON.stringify(response).slice(0, 800)}`
    );
  } finally {
    await openai.conversations.delete(conversation.id).catch(() => undefined);
  }

  if (!outputText) {
    // Fallback to chat completions against the Foundry model deployment
    const completion = await openai.chat.completions.create({
      model: config.modelDeployment,
      messages: [
        { role: "system", content: AGENT_INSTRUCTIONS },
        { role: "user", content: emailText },
      ],
    });
    outputText = completion.choices?.[0]?.message?.content?.trim() ?? "";
    log?.(
      `Foundry chat completion fallback: rawOutput=${JSON.stringify(outputText)}`
    );
  }

  if (!outputText) {
    throw new Error("Foundry returned an empty response.");
  }

  return normalizeDecision(outputText);
}
