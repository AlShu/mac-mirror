#!/usr/bin/env python3

import csv
import sys
from google.ads.googleads.client import GoogleAdsClient
from google.ads.googleads.errors import GoogleAdsException


def load_keywords(path):
    with open(path, "r", encoding="utf-8") as f:
        return [
            line.strip()
            for line in f
            if line.strip() and not line.startswith("#")
        ]


def main():
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} keywords.txt [output.csv]")
        sys.exit(1)

    keywords_file = sys.argv[1]
    output_file = sys.argv[2] if len(sys.argv) > 2 else "keyword-stats.csv"

    keywords = load_keywords(keywords_file)

    if not keywords:
        print("No keywords found.")
        sys.exit(1)

    # google-ads.yaml should be in ~/.google-ads.yaml
    # or set GOOGLE_ADS_CONFIGURATION_FILE_PATH.
    client = GoogleAdsClient.load_from_storage()

    # Replace with your Google Ads customer ID.
    # Hyphens are accepted by the client, but keeping it numeric is safer.
    customer_id = client.login_customer_id

    keyword_plan_service = client.get_service("KeywordPlanIdeaService")

    # English + United States by default.
    # Change these resource names for other markets.
    language_resource = (
        keyword_plan_service.language_constant_path(1000)
    )  # English

    geo_resource = (
        keyword_plan_service.geo_target_constant_path(2840)
    )  # United States

    results = []

    try:
        response = keyword_plan_service.generate_keyword_historical_metrics(
            customer_id=customer_id,
            keywords=keywords,
            language=language_resource,
            geo_target_constants=[geo_resource],
            include_adult_keywords=False,
        )

        for result in response.results:
            metrics = result.keyword_metrics

            competition = metrics.competition.name

            results.append({
                "keyword": result.text,
                "avg_monthly_searches": metrics.avg_monthly_searches,
                "competition": competition,
                "low_top_of_page_bid_micros": (
                    metrics.low_top_of_page_bid_micros
                ),
                "high_top_of_page_bid_micros": (
                    metrics.high_top_of_page_bid_micros
                ),
            })

    except GoogleAdsException as ex:
        print("Google Ads API request failed.")
        for error in ex.failure.errors:
            print(f"  {error.message}")
        sys.exit(1)

    # Highest search volume first.
    results.sort(
        key=lambda x: x["avg_monthly_searches"] or 0,
        reverse=True,
    )

    with open(output_file, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(
            f,
            fieldnames=[
                "keyword",
                "avg_monthly_searches",
                "competition",
                "low_top_of_page_bid_micros",
                "high_top_of_page_bid_micros",
            ],
        )
        writer.writeheader()
        writer.writerows(results)

    print(f"Wrote {len(results)} keywords to {output_file}")


if __name__ == "__main__":
    main()

