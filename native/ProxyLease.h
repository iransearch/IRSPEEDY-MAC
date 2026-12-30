// Functions are internal to the signed daemon. Call only from its serial queue.
#pragma once
int IRSProxyAcquire(int port, int enginePID, int clientPID, unsigned int uid);
int IRSProxyActive(void);
int IRSProxyRestore(void);
int IRSProxyOwnerValid(int port, int enginePID, int clientPID, unsigned int uid);
int IRSProxyOwnerAlive(void);
void IRSProxyOwnerForget(void);
