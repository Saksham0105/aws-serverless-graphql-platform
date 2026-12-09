import { buildSchema } from "graphql";

export const typeDefs = /* GraphQL */ `
  type Task {
    id: ID!
    title: String!
    done: Boolean!
    createdAt: String!
  }

  enum TaskEventType {
    CREATED
    UPDATED
    DELETED
  }

  type TaskEvent {
    type: TaskEventType!
    task: Task!
  }

  "End-to-end health of every hop: Lambda -> RDS Proxy -> RDS, and Lambda -> internal ALB -> Fargate."
  type Health {
    lambda: String!
    database: String!
    "ok, unreachable, or disabled when no read replica is provisioned (reads then use the primary)."
    readReplica: String!
    graphqlServer: String!
    graphqlServerVersion: String
    region: String!
  }

  type Query {
    tasks: [Task!]!
    task(id: ID!): Task
    health: Health!
  }

  type Mutation {
    createTask(title: String!): Task!
    toggleTask(id: ID!): Task!
    deleteTask(id: ID!): Task!
  }

  type Subscription {
    taskChanged: TaskEvent!
  }
`;

/** Executable schema without resolvers, used to validate and execute subscription documents. */
export const subscriptionSchema = buildSchema(typeDefs);

export interface Task {
  id: string;
  title: string;
  done: boolean;
  createdAt: string;
}

export type TaskEventType = "CREATED" | "UPDATED" | "DELETED";
export interface TaskEvent {
  type: TaskEventType;
  task: Task;
}
