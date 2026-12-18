#ifndef MAGSAFE_LED_SMC_TYPES_H
#define MAGSAFE_LED_SMC_TYPES_H

#include <stddef.h>
#include <stdint.h>

#define SMC_SELECTOR_HANDLE_YPC_EVENT 2U
#define SMC_CMD_READ_BYTES            5U
#define SMC_CMD_WRITE_BYTES           6U
#define SMC_CMD_READ_KEYINFO          9U

/* FourCC 'ACLC' (AC Adapter LED Control) = 0x41434C43 */
#define SMC_KEY_ACLC                  0x41434C43U

typedef struct {
    uint8_t  major;
    uint8_t  minor;
    uint8_t  build;
    uint8_t  reserved;
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t  dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t                key;
    SMCKeyData_vers_t       vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t    keyInfo;
    uint8_t                 result;
    uint8_t                 status;
    uint8_t                 data8;
    uint32_t                data32;
    uint8_t                 bytes[32];
} SMCKeyData_t;

_Static_assert(sizeof(SMCKeyData_t) == 80, "SMCKeyData_t ABI size must be 80 bytes");

#endif /* MAGSAFE_LED_SMC_TYPES_H */
