use std::io::{self, IsTerminal};

use anyhow::Result;
use opentelemetry::trace::{TraceContextExt, TracerProvider};
use opentelemetry_sdk::trace::SdkTracerProvider;
use tracing::Span;
use tracing_opentelemetry::OpenTelemetrySpanExt;
use tracing_subscriber::{EnvFilter, fmt, layer::SubscriberExt, util::SubscriberInitExt};

pub(crate) fn init() -> Result<SdkTracerProvider> {
    let provider = SdkTracerProvider::builder().build();
    let subscriber = tracing_subscriber::registry()
        .with(EnvFilter::new("agent_vault=info"))
        .with(tracing_opentelemetry::layer().with_tracer(provider.tracer("agent-vault")));
    let output = fmt::layer().with_writer(io::stderr);
    if io::stderr().is_terminal() {
        subscriber.with(output.pretty()).try_init()?;
    } else {
        subscriber.with(output.json()).try_init()?;
    }
    Ok(provider)
}

pub(crate) fn record_trace_id() {
    let span = Span::current();
    let context = span.context();
    let trace = context.span();
    if trace.span_context().is_valid() {
        span.record(
            "trace_id",
            tracing::field::display(trace.span_context().trace_id()),
        );
    }
}
