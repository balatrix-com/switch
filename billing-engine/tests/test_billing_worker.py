from decimal import Decimal

import pytest

from billing_service import RatingError
from billing_worker import settlement_currency


def test_failed_zero_second_call_uses_wallet_currency_without_charge() -> None:
    cdr = {"customerId": "tenant", "answered": False, "billsec": 0}
    result = {"customerCharge": Decimal("0"), "carrierCost": Decimal("0")}
    assert settlement_currency(cdr, result, {"currency": "USD"}) == "USD"


def test_answered_zero_second_call_uses_wallet_currency() -> None:
    cdr = {"customerId": "tenant", "answered": True, "billsec": 0}
    assert settlement_currency(cdr, {}, {"currency": "USD"}) == "USD"


@pytest.mark.parametrize("rated_currency", [None, "EUR"])
def test_billable_call_rejects_missing_or_mismatched_card_currency(rated_currency: str | None) -> None:
    cdr = {"customerId": "tenant", "answered": True, "billsec": 5}
    with pytest.raises(RatingError):
        settlement_currency(cdr, {"currency": rated_currency}, {"currency": "USD"})


def test_billable_call_accepts_matching_card_currency() -> None:
    cdr = {"customerId": "tenant", "answered": True, "billsec": 5}
    assert settlement_currency(cdr, {"currency": "USD"}, {"currency": "USD"}) == "USD"
