# Segurança e uso responsável

O Suporte de TI é uma ferramenta administrativa. Execute somente em computadores sob sua responsabilidade ou com autorização explícita.

## Privilégios

O script principal verifica se está sendo executado como administrador e solicita elevação quando necessário. Algumas rotinas podem não funcionar em edições ou configurações específicas do Windows.

## Operações que exigem atenção

Dependendo da opção escolhida, o utilitário pode:

- remover arquivos temporários e caches;
- alterar valores do Registro do Windows, com mecanismos de backup e reversão implementados em determinadas rotinas;
- executar ferramentas nativas de reparo e verificação do Windows;
- alterar parâmetros de rede ou inicialização;
- gerenciar contas e perfis locais;
- criar ou iniciar procedimentos de restauração;
- remover dados locais de navegação, caso o operador selecione explicitamente essa ação.

Antes de executar, confirme o equipamento, o usuário conectado, o escopo da ação e a existência de backup adequado.

## Dados locais

O programa grava logs, relatórios e backups de configurações em diretórios locais junto ao script (ou no caminho de relatório informado). Esses arquivos podem incluir nomes de estação, identificadores de usuário, inventário e eventos do Windows. Não publique esses arquivos sem revisão e anonimização.

## Ambiente corporativo

Em estações gerenciadas, valide previamente as rotinas com as equipes responsáveis por segurança, infraestrutura e suporte. Não contorne políticas de domínio, EDR, antivírus ou controles corporativos.

## Reporte de problemas

Ao relatar um problema, remova nomes de usuários, nomes de computadores, endereços IP públicos, domínios internos, identificadores e outros dados sensíveis dos logs e relatórios anexados.
