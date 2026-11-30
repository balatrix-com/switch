import { BadRequestException } from '@nestjs/common';
import { RateCardType } from '@prisma/client';
import { BillingService } from './billing.service';
import { CustomerNumbersService } from '../customer-numbers/customer-numbers.service';

describe('Customer rate card currency', () => {
  it('rejects a default card in a different currency', async () => {
    const prisma = {
      customer: { findUnique: jest.fn().mockResolvedValue({ id: 'customer-1', currency: 'USD' }) },
      rateCard: { findFirst: jest.fn().mockResolvedValue({ id: 'card-1', currency: 'EUR' }) },
      customerRateCard: { upsert: jest.fn() },
    };
    const service = new BillingService(prisma as never, {} as never);

    await expect(service.assignCustomerRateCard('customer-1', { rateCardId: 'card-1' }))
      .rejects.toThrow('Rate card currency EUR must match customer currency USD');
    expect(prisma.customerRateCard.upsert).not.toHaveBeenCalled();
  });

  it('rejects a DID override in a different currency', async () => {
    const prisma = {
      customerNumber: { findFirst: jest.fn().mockResolvedValue({ id: 'number-1' }) },
      customer: { findUnique: jest.fn().mockResolvedValue({ currency: 'USD' }) },
      rateCard: { findFirst: jest.fn().mockResolvedValue({ currency: 'EUR' }) },
      numberSettings: { upsert: jest.fn() },
    };
    const service = new CustomerNumbersService(prisma as never, {} as never, {} as never);

    await expect(service.updateSettings('customer-1', 'number-1', { providerRateCardId: 'card-1' }))
      .rejects.toThrow('Rate card currency EUR must match customer currency USD');
    expect(prisma.numberSettings.upsert).not.toHaveBeenCalled();
  });

  it('does not allow changing an assigned customer card currency', async () => {
    const prisma = {
      rateCard: { findUnique: jest.fn().mockResolvedValue({ id: 'card-1', type: RateCardType.CUSTOMER, currency: 'USD' }), update: jest.fn() },
      customerRateCard: { count: jest.fn().mockResolvedValue(1) },
      numberSettings: { count: jest.fn().mockResolvedValue(0) },
    };
    const service = new BillingService(prisma as never, {} as never);

    await expect(service.updateRateCard('card-1', { currency: 'EUR' }))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(prisma.rateCard.update).not.toHaveBeenCalled();
  });
});
