// First-login bootstrap only. Never changes an existing user's password.
const { PrismaClient } = require('/opt/switch/backend/node_modules/@prisma/client');
const bcrypt = require('/opt/switch/backend/node_modules/bcryptjs');

async function main() {
  const email = (process.env.SUPERADMIN_EMAIL || '').trim().toLowerCase();
  const password = process.env.SUPERADMIN_PASSWORD || '';
  if (!email.includes('@') || password.length < 16 || password === 'CHANGE_ME') {
    throw new Error('Set SUPERADMIN_EMAIL and a new 16+ character SUPERADMIN_PASSWORD');
  }
  const prisma = new PrismaClient();
  try {
    const existing = await prisma.user.findUnique({ where: { email } });
    if (existing) {
      console.log('Admin email already exists; no credentials changed');
      return;
    }
    await prisma.user.create({ data: {
      email, passwordHash: await bcrypt.hash(password, 12), name: 'Super Administrator',
      role: 'SUPER_ADMIN', status: 'ACTIVE',
    }});
    console.log(`Created first Super Admin: ${email}`);
  } finally {
    await prisma.$disconnect();
  }
}
main().catch((error) => { console.error(error.message); process.exitCode = 1; });
