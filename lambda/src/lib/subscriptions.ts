import {
  ApiGatewayManagementApiClient,
  GoneException,
  PostToConnectionCommand,
} from "@aws-sdk/client-apigatewaymanagementapi";
import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import {
  BatchWriteCommand,
  DynamoDBDocumentClient,
  GetCommand,
  PutCommand,
  QueryCommand,
} from "@aws-sdk/lib-dynamodb";
import { execute, parse, validate, type DocumentNode, type ExecutionResult } from "graphql";
import { subscriptionSchema, type TaskEvent } from "./schema.js";
import { env, log } from "./env.js";

const ddb = DynamoDBDocumentClient.from(new DynamoDBClient({}));
const TWO_HOURS = 2 * 60 * 60; // API Gateway WebSocket connections live at most 2h

/** Marker row written at $connect. It records who owns the connection. */
export const CONNECTION_ITEM = "#connection";
export const OWNER_INDEX = "byOwner";

export interface SubscriptionRecord {
  connectionId: string;
  subscriptionId: string;
  ownerSub: string;
  query?: string;
  ttl: number;
}

const ttl = () => Math.floor(Date.now() / 1000) + TWO_HOURS;

/** Parses and validates a subscription document against the schema. */
export function parseSubscription(query: string): DocumentNode {
  const document = parse(query);
  const errors = validate(subscriptionSchema, document);
  if (errors.length) throw new Error(errors.map((e) => e.message).join("; "));

  const op = document.definitions.find((d) => d.kind === "OperationDefinition");
  if (!op || op.kind !== "OperationDefinition" || op.operation !== "subscription") {
    throw new Error("Only subscription operations are accepted on this socket");
  }
  return document;
}

/** Resolves the client's own selection set against an event, just as graphql-js does for subscriptions. */
export async function renderEvent(query: string, event: TaskEvent): Promise<ExecutionResult> {
  return execute({
    schema: subscriptionSchema,
    document: parse(query),
    rootValue: { taskChanged: event },
  });
}

/** Called on $connect with the subject the authorizer verified. */
export async function saveConnection(connectionId: string, ownerSub: string) {
  await ddb.send(
    new PutCommand({
      TableName: env("CONNECTIONS_TABLE"),
      Item: { connectionId, subscriptionId: CONNECTION_ITEM, ownerSub, ttl: ttl() } satisfies SubscriptionRecord,
    }),
  );
}

export async function getConnectionOwner(connectionId: string): Promise<string | undefined> {
  const { Item } = await ddb.send(
    new GetCommand({
      TableName: env("CONNECTIONS_TABLE"),
      Key: { connectionId, subscriptionId: CONNECTION_ITEM },
    }),
  );
  return (Item as SubscriptionRecord | undefined)?.ownerSub;
}

export async function saveSubscription(connectionId: string, subscriptionId: string, query: string, ownerSub: string) {
  await ddb.send(
    new PutCommand({
      TableName: env("CONNECTIONS_TABLE"),
      Item: { connectionId, subscriptionId, query, ownerSub, ttl: ttl() } satisfies SubscriptionRecord,
    }),
  );
}

export async function removeConnection(connectionId: string) {
  const table = env("CONNECTIONS_TABLE");
  const { Items = [] } = await ddb.send(
    new QueryCommand({
      TableName: table,
      KeyConditionExpression: "connectionId = :c",
      ExpressionAttributeValues: { ":c": connectionId },
      ProjectionExpression: "connectionId, subscriptionId",
    }),
  );
  for (let i = 0; i < Items.length; i += 25) {
    await ddb.send(
      new BatchWriteCommand({
        RequestItems: {
          [table]: Items.slice(i, i + 25).map((key) => ({ DeleteRequest: { Key: key } })),
        },
      }),
    );
  }
}

/**
 * Pushes a TaskEvent to the owner's subscriptions only, using a Query on the ownerSub GSI
 * (no table scan, and other users never see each other's events).
 */
export async function publish(event: TaskEvent, ownerSub: string, endpoint = env("WS_ENDPOINT")) {
  const api = new ApiGatewayManagementApiClient({ endpoint });
  const { Items = [] } = await ddb.send(
    new QueryCommand({
      TableName: env("CONNECTIONS_TABLE"),
      IndexName: OWNER_INDEX,
      KeyConditionExpression: "ownerSub = :o",
      ExpressionAttributeValues: { ":o": ownerSub },
    }),
  );
  const subs = (Items as SubscriptionRecord[]).filter((s) => s.subscriptionId !== CONNECTION_ITEM && s.query);

  await Promise.allSettled(
    subs.map(async (sub) => {
      const payload = await renderEvent(sub.query!, event);
      try {
        await api.send(
          new PostToConnectionCommand({
            ConnectionId: sub.connectionId,
            Data: JSON.stringify({ type: "next", id: sub.subscriptionId, payload }),
          }),
        );
      } catch (err) {
        if (err instanceof GoneException) {
          await removeConnection(sub.connectionId); // client went away
        } else {
          log.warn("postToConnection failed", { connectionId: sub.connectionId, err: String(err) });
        }
      }
    }),
  );
  log.info("published task event", { type: event.type, subscribers: subs.length });
}
