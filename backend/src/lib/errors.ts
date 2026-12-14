/** An error that is safe to show to API clients. */
export class ApiError extends Error {
  constructor(
    readonly statusCode: number,
    readonly code: string,
    message: string,
    readonly details?: unknown,
  ) {
    super(message);
  }
}

export const unauthorized = (msg = "Sign in required") => new ApiError(401, "unauthenticated", msg);
export const forbidden = (msg = "You don't have permission to do this") => new ApiError(403, "forbidden", msg);
export const notFound = (what = "Resource") => new ApiError(404, "not_found", `${what} not found`);
export const conflict = (msg: string) => new ApiError(409, "conflict", msg);
export const badRequest = (msg: string, details?: unknown) => new ApiError(400, "invalid_request", msg, details);
