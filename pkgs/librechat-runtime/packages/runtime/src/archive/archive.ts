import { StatusCodes } from "http-status-codes";
import { authorised } from "#runtime/mcp/mcp-router";
import { archiveArguments } from "#runtime/archive/arguments";

export {
  ArchiveArgumentsError,
  archiveArguments,
} from "#runtime/archive/arguments";

export class ArchiveBroker {
  private readonly token: string;
  private readonly query: (args: string[]) => Promise<string>;

  constructor(token: string, query: (args: string[]) => Promise<string>) {
    this.token = token;

    this.query = query;
  }

  async route(request: Request): Promise<Response> {
    if (!authorised(request.headers.get("authorization"), this.token)) {
      return new Response(null, { status: StatusCodes.UNAUTHORIZED });
    }

    if (
      request.method !== "POST" ||
      new URL(request.url).pathname !== "/query"
    ) {
      return new Response(null, { status: StatusCodes.NOT_FOUND });
    }

    let args: string[];

    try {
      const raw: unknown = await request.json();

      args = archiveArguments(raw);
    } catch (error) {
      return Response.json(
        { error: error instanceof Error ? error.name : "ArchiveRequestError" },
        { status: StatusCodes.BAD_REQUEST },
      );
    }

    const result = await this.query(args);

    return new Response(result, {
      headers: { "content-type": "application/json" },
    });
  }
}
