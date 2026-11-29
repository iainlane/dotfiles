import { OperationalError, UsageError } from "#cli/application/command-errors";

export class ArchiveArgumentsUsageError extends UsageError {
  override readonly message =
    "Invalid arguments. Run librechat-runtime archive session --help for bounded query options.";

  constructor(cause: unknown) {
    super({ cause });
  }
}

export class GuestStartupError extends OperationalError {
  override readonly message =
    "Could not start the LibreChat guest service. Check its configuration and logs.";

  constructor(cause: unknown) {
    super({ cause });
  }
}

export class GuestOperationError extends OperationalError {
  override readonly message =
    "The LibreChat guest operation failed. Check the guest service logs.";

  constructor(cause: unknown) {
    super({ cause });
  }
}

export class ArchiveQueryError extends OperationalError {
  override readonly message =
    "The read-only AgentsView archive query failed. Check the archive service.";

  constructor(cause: unknown) {
    super({ cause });
  }
}

export class ArchiveHttpError extends OperationalError {
  override readonly message =
    "The read-only AgentsView archive query failed. Check the archive service.";
  readonly httpStatus: number;

  constructor(httpStatus: number) {
    super();
    this.httpStatus = httpStatus;
  }
}
