export abstract class UsageError extends Error {
  readonly status = 2;

  constructor(options?: ErrorOptions) {
    super(undefined, options);
    this.name = new.target.name;
  }
}

export abstract class OperationalError extends Error {
  readonly status = 1;

  constructor(options?: ErrorOptions) {
    super(undefined, options);
    this.name = new.target.name;
  }
}

export async function operational<T>(
  Failure: new (cause: unknown) => OperationalError,
  operation: () => Promise<T>,
): Promise<T> {
  try {
    return await operation();
  } catch (cause) {
    if (cause instanceof OperationalError || cause instanceof UsageError) {
      throw cause;
    }
    throw new Failure(cause);
  }
}
