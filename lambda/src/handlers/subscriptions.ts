import {
  ApiGatewayManagementApiClient,
  PostToConnectionCommand,
} from "@aws-sdk/client-apigatewaymanagementapi";
import type { APIGatewayProxyResult, APIGatewayProxyWebsocketEventV2 } from "aws-lambda";
import {
  getConnectionOwner,
  parseSubscription,
  removeConnection,
  saveConnection,
  saveSubscription,
} from "../lib/subscriptions.js";
import { log } from "../lib/env.js";

/**
 * Handles every route of the API Gateway WebSocket API.
 * Client protocol (small and graphql-ws inspired):
 *   -> {"action":"subscribe","id":"1","query":"subscription { taskChanged { type task { id title } } }"}
 *   <- {"type":"subscribed","id":"1"}
 *   <- {"type":"next","id":"1","payload":{"data":{...}}}      (pushed on every mutation)
 *   -> {"action":"unsubscribe"}
 */
type WsEvent = APIGatewayProxyWebsocketEventV2 & {
  headers?: Record<string, string | undefined>;
  requestContext: { authorizer?: { sub?: string } };
};

export const handler = async (event: WsEvent): Promise<APIGatewayProxyResult> => {
  const { routeKey, connectionId, domainName, stage } = event.requestContext;

  const reply = (data: unknown) =>
    new ApiGatewayManagementApiClient({ endpoint: `https://${domainName}/${stage}` }).send(
      new PostToConnectionCommand({ ConnectionId: connectionId, Data: JSON.stringify(data) }),
    );

  switch (routeKey) {
    case "$connect": {
      // Browsers always send Origin, so only our own frontend may open a socket.
      const origin = event.headers?.Origin ?? event.headers?.origin;
      const allowed = process.env.ALLOWED_ORIGIN;
      if (allowed && origin !== allowed) {
        log.warn("websocket connect rejected", { origin });
        return { statusCode: 403, body: "Forbidden" };
      }
      // The $connect authorizer already verified the Cognito token; remember who owns the socket.
      const sub = event.requestContext.authorizer?.sub;
      if (!sub) return { statusCode: 401, body: "Unauthorized" };
      await saveConnection(connectionId, sub);
      return { statusCode: 200, body: "Connected" };
    }

    case "$disconnect":
      await removeConnection(connectionId);
      return { statusCode: 200, body: "Disconnected" };

    case "subscribe": {
      const body = JSON.parse(event.body ?? "{}") as { id?: string; query?: string };
      const id = body.id ?? "1";
      try {
        parseSubscription(body.query ?? "");
      } catch (err) {
        await reply({ type: "error", id, message: (err as Error).message });
        return { statusCode: 400, body: "Invalid subscription" };
      }
      const owner = await getConnectionOwner(connectionId);
      if (!owner) {
        await reply({ type: "error", id, message: "Connection is not authenticated" });
        return { statusCode: 401, body: "Unauthorized" };
      }
      await saveSubscription(connectionId, id, body.query!, owner);
      await reply({ type: "subscribed", id });
      return { statusCode: 200, body: "Subscribed" };
    }

    case "unsubscribe":
      await removeConnection(connectionId);
      return { statusCode: 200, body: "Unsubscribed" };

    default:
      await reply({ type: "error", message: `Unknown action. Use "subscribe" or "unsubscribe".` });
      return { statusCode: 400, body: "Unknown action" };
  }
};
