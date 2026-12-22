# Running this on Azure

The project targets DuckDB locally and BigQuery as its warehouse. This folder is
the Azure path: the same models, orchestrated by Data Factory and served to
Power BI.

## What is here

| File | What it is |
|---|---|
| `adf/pipeline_audience_daily.json` | The nightly pipeline: land the device feeds in ADLS Gen2 as Parquet, run `dbt build`, export the Power BI star schema, trigger the dataset refresh |

The pipeline is a real ADF pipeline definition and is importable as written.
**It has not been run against a live Azure subscription**, and the README says so
rather than implying otherwise. What it demonstrates is the orchestration design:
the dependency graph, where the quality gate sits, and the failure behaviour.

## The one decision worth reading

`RunDbtBuild` has `retry: 0`, unlike the two copy activities above it which retry
twice. A copy that fails on a transient storage error should be retried. A `dbt
build` that fails has failed a test, and the test that matters most here is
`assert_no_unconsented_devices_in_segments`. Retrying a governance failure until
it passes is how a control becomes decoration, so the pipeline stops instead, and
`ExportPowerBiDataset` and the dataset refresh never run. The report keeps showing
yesterday's numbers, which is the correct outcome: stale and right beats fresh and
wrong when the wrongness is "we targeted people who did not consent".

## Deploying it on the free tier

1. Create a Data Factory, an ADLS Gen2 storage account and a Batch account.
2. Create linked services named `ls_adls_raw` and `ls_batch_account`, and the
   datasets the pipeline references (`ds_device_profiles_raw`,
   `ds_device_profiles_parquet`, `ds_device_telemetry_raw`,
   `ds_device_telemetry_parquet`).
3. Import `adf/pipeline_audience_daily.json` via **Author → Pipeline → Import from
   pipeline template**, or `az datafactory pipeline create --pipeline @adf/pipeline_audience_daily.json`.
4. Give the Data Factory managed identity the Power BI workspace Contributor role
   so the `RefreshPowerBiDataset` web activity can authenticate as MSI.
5. Supply `powerBiWorkspaceId` and `powerBiDatasetId` at trigger time.

Running it end to end costs a few dollars of Batch time. Nothing in this folder
should be described as production-operated until it has been.
