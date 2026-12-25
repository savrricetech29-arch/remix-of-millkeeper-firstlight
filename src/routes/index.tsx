import { createFileRoute, redirect } from "@tanstack/react-router";

// The app has no public home page: everyone starts on the dashboard, which asks
// for sign-in first when needed.
export const Route = createFileRoute("/")({
  beforeLoad: () => {
    throw redirect({ to: "/dashboard" });
  },
});
