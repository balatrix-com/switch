import { Prisma } from '@prisma/client';
import { WalletService } from './wallet.service';

const dec = (value: string) => new Prisma.Decimal(value);

describe('WalletService debt repayment', () => {
  function setup(cash: string, debt: string) {
    const current = {
      customerId: '482692', currency: 'USD', fiatBalance: dec(cash),
      creditUsed: dec(debt), creditLimit: dec('0'),
      didFreeMinutes: 0, obFreeMinutes: 0,
    };
    const created: Array<Record<string, unknown>> = [];
    const tx = {
      $queryRaw: jest.fn().mockResolvedValue([{ id: 'wallet-id' }]),
      customerWallet: {
        findUnique: jest.fn().mockResolvedValue(current),
        update: jest.fn().mockImplementation(({ data }) => Promise.resolve({
          ...current, fiatBalance: data.fiatBalance,
          creditUsed: data.creditUsed,
          creditLimit: data.creditLimit ?? current.creditLimit,
        })),
      },
      transaction: { create: jest.fn().mockImplementation(({ data }) => {
        created.push(data);
        return Promise.resolve(data);
      }) },
    };
    const prisma = { $transaction: (callback: (client: typeof tx) => Promise<unknown>) => callback(tx) };
    return { service: new WalletService(prisma as never), tx, created };
  }

  it('repays old debt from a top-up and records both movements', async () => {
    const { service, created } = setup('1.35', '6.31');
    const wallet = await service.adjustWallet('482692', { topup_amount: 50 });
    expect(wallet.fiatBalance.toString()).toBe('45.04');
    expect(wallet.creditUsed.toString()).toBe('0');
    expect(created.map((entry) => entry.sourceType)).toEqual(['topup', 'credit_repayment']);
    expect((created[0].fiatDebitAmount as Prisma.Decimal).toString()).toBe('-50');
    expect((created[1].fiatDebitAmount as Prisma.Decimal).toString()).toBe('6.31');
    expect((created[1].creditDebitAmount as Prisma.Decimal).toString()).toBe('-6.31');
  });

  it('leaves residual debt when a top-up is smaller than the debt', async () => {
    const { service, created } = setup('0', '6.31');
    const wallet = await service.topUp('482692', { amount: 2 });
    expect(wallet.fiatBalance.toString()).toBe('0');
    expect(wallet.creditUsed.toString()).toBe('4.31');
    expect(created.map((entry) => entry.sourceType)).toEqual(['topup', 'credit_repayment']);
  });

  it('does not create a repayment entry when no debt exists', async () => {
    const { service, created } = setup('1.35', '0');
    const wallet = await service.topUp('482692', { amount: 50 });
    expect(wallet.fiatBalance.toString()).toBe('51.35');
    expect(created.map((entry) => entry.sourceType)).toEqual(['topup']);
  });

  it('changes only the credit limit and records the old and new values', async () => {
    const { service, tx, created } = setup('10', '0');
    const wallet = await service.adjustWallet('482692', { credit_limit: 25, reason: 'Approved by finance' });
    expect(wallet.creditLimit.toString()).toBe('25');
    expect(wallet.fiatBalance.toString()).toBe('10');
    expect(tx.customerWallet.update).toHaveBeenCalledWith(expect.objectContaining({ data: expect.objectContaining({ creditLimit: dec('25') }) }));
    expect(created[0].notes).toContain('Credit limit 0 → 25. Approved by finance');
  });

  it('requires a reason before changing a credit limit', async () => {
    const { service, tx } = setup('10', '0');
    await expect(service.adjustWallet('482692', { credit_limit: 25 })).rejects.toThrow('reason is required');
    expect(tx.customerWallet.update).not.toHaveBeenCalled();
  });
});
